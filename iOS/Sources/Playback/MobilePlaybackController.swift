import Foundation
import os
import SwiftUI
import UIKit
import ImageIO
import CoreGraphics
import WidgetKit
import SonoKeepCore
import SonoKeepMetadata
import SonoKeepAudio

/// Dedicated high-frequency playback clock so 10 Hz progress ticks only re-render scrubbers,
/// lyrics, and progress bars rather than invalidating the root scene and iPad menu bar.
@MainActor
public final class MobilePlaybackClock: ObservableObject {
    @Published public var currentTime: Double = 0.0
    @Published public var duration: Double = 0.0
    @Published public var sleepTimerRemainingSeconds: Double? = nil

    public init(
        currentTime: Double = 0.0,
        duration: Double = 0.0,
        sleepTimerRemainingSeconds: Double? = nil
    ) {
        self.currentTime = currentTime
        self.duration = duration
        self.sleepTimerRemainingSeconds = sleepTimerRemainingSeconds
    }
}

/// Central `@MainActor` playback controller for SonoKeep on iPhone and iPad.
///
/// Owns:
/// - Obedient playback queue (exact user order, zero auto-inserted tracks)
/// - Musicolet-style persisted Saved Queues (restoring exact index and playback position)
/// - Native gapless `MobileAudioEngine` with optional smart crossfade (OFF by default)
/// - Per-output-route EQ automatic switching (`PerRouteEQStore`)
/// - ReplayGain & background on-device Loudness Levelling
/// - Local embedded / `.lrc` lyrics loading (zero online lookups)
/// - Sleep timer (presets, custom minutes, and "End of this song")
/// - On-device play history, play counts, and `change_log` delta recording
/// - `MPNowPlayingInfoCenter`, `MPRemoteCommandCenter`, and `WidgetNowPlayingSnapshot` updates
@MainActor
public final class MobilePlaybackController: ObservableObject, MobilePlaybackControlling {

    // MARK: - Persistence Keys

    private enum DefaultsKey {
        static let perRouteEQ = "audio.sonokeep.mobile.perRouteEQ.v1"
        static let crossfadeEnabled = "audio.sonokeep.mobile.crossfadeEnabled.v1"
        static let crossfadeDuration = "audio.sonokeep.mobile.crossfadeDuration.v1"
        static let loudnessLevelling = "audio.sonokeep.mobile.loudnessLevelling.v1"
        static let activeAccentRawValue = "audio.sonokeep.mobile.activeAccentRawValue.v1"
        static let stereoMatrix = "audio.sonokeep.mobile.stereoMatrix.v1"
        static let convolution = "audio.sonokeep.mobile.convolution.v1"
        static let transitionIntelligence = "audio.sonokeep.mobile.transitionIntelligence.v1"
        static let matchUSBDACSampleRate = "audio.sonokeep.mobile.matchUSBDACSampleRate.v1"
        static let playbackRate = "audio.sonokeep.mobile.playbackRate.v1"
        static let preservePitch = "audio.sonokeep.mobile.preservePitch.v1"
        static let gesturePreferences = "audio.sonokeep.mobile.gesturePreferences.v1"
        static let lyricsOffsets = "audio.sonokeep.mobile.lyricsOffsets.v1"
        static let savedQueueSessionStates = "audio.sonokeep.mobile.savedQueueSessionStates.v1"
    }

    // MARK: - MobilePlaybackControlling Published Properties

    public let clock = MobilePlaybackClock()

    @Published public private(set) var currentTrack: Track?
    @Published public private(set) var isPlaying: Bool = false
    public var currentTime: Double {
        get { clock.currentTime }
        set {
            if abs(clock.currentTime - newValue) > 0.001 || newValue == 0 {
                clock.currentTime = newValue
            }
        }
    }
    public var duration: Double {
        get { clock.duration }
        set {
            if abs(clock.duration - newValue) > 0.001 || newValue == 0 {
                clock.duration = newValue
            }
        }
    }
    @Published public private(set) var queue: [Track] = []
    @Published public private(set) var currentQueueIndex: Int = 0
    @Published public private(set) var isShuffleEnabled: Bool = false
    // A track ID identifies a recording, not an occurrence. Keep original positions
    // alongside shuffled entries, so repeats, edits and insertions survive unshuffle.
    private var originalPositions: [Int]?
    @Published public private(set) var savedQueues: [SavedQueue] = []
    @Published public private(set) var queueError: String?
    private var inMemorySavedTracks: [UUID: [Track]] = [:]
    @Published public private(set) var activeSavedQueueID: UUID?
    @Published public private(set) var telemetry: MobilePlaybackTelemetry = MobilePlaybackTelemetry()

    @Published public var perRouteEQ: PerRouteEQStore {
        didSet {
            persistPerRouteEQ()
            applyActiveRouteEQToEngine()
        }
    }

    /// Optional crossfade: OFF by default. Never crossfades consecutive tracks from the same album.
    @Published public var crossfadeEnabled: Bool {
        didSet {
            userDefaults.set(crossfadeEnabled, forKey: DefaultsKey.crossfadeEnabled)
            engine.crossfadeEnabled = crossfadeEnabled
        }
    }

    @Published public var crossfadeDurationSeconds: Double {
        didSet {
            let clamped = max(0.5, min(12.0, crossfadeDurationSeconds))
            if clamped != crossfadeDurationSeconds {
                crossfadeDurationSeconds = clamped
                return
            }
            userDefaults.set(crossfadeDurationSeconds, forKey: DefaultsKey.crossfadeDuration)
            engine.crossfadeDurationSeconds = crossfadeDurationSeconds
        }
    }

    @Published public var loudnessLevellingEnabled: Bool {
        didSet {
            userDefaults.set(loudnessLevellingEnabled, forKey: DefaultsKey.loudnessLevelling)
            syncReplayGainSettingsToEngine()
            if loudnessLevellingEnabled {
                startBackgroundLoudnessScan()
            }
        }
    }

    public var sleepTimerRemainingSeconds: Double? {
        get { clock.sleepTimerRemainingSeconds }
        set { clock.sleepTimerRemainingSeconds = newValue }
    }
    @Published public private(set) var isSleepTimerTimedActive: Bool = false
    @Published public private(set) var sleepTimerEndOfSong: Bool = false
    @Published public private(set) var sleepTimerMode: MobileSleepTimerMode = .off
    @Published public private(set) var lastPlaybackError: String?

    // MARK: - Wave M2 Audio Lab, Speed, Loop, Bookmarks, Lyrics Sync & Gestures (100% Free)

    @Published public var isEQBypassedForCompare: Bool = false {
        didSet {
            applyActiveRouteEQToEngine()
        }
    }
    @Published public private(set) var eqUndoHistory: [PerRouteEQStore] = []
    public var canUndoEQChange: Bool { !eqUndoHistory.isEmpty }

    @Published public var stereoMatrixSettings: StereoMatrixSettings {
        didSet {
            persistCodable(stereoMatrixSettings, forKey: DefaultsKey.stereoMatrix)
            engine.applyStereoMatrixSettings(stereoMatrixSettings)
            syncEngineDSPStagesToTelemetry()
        }
    }

    @Published public var convolutionSettings: ConvolutionSettings {
        didSet {
            persistCodable(convolutionSettings, forKey: DefaultsKey.convolution)
            engine.applyConvolutionSettings(convolutionSettings)
            syncEngineDSPStagesToTelemetry()
        }
    }
    @Published public private(set) var loadedImpulseInfo: LoadedImpulseInfo?

    @Published public var transitionSettings: TransitionIntelligenceSettings {
        didSet {
            persistCodable(transitionSettings, forKey: DefaultsKey.transitionIntelligence)
            engine.transitionIntelligenceSettings = transitionSettings
            refreshPreloadedNextTrack()
        }
    }

    @Published public var matchUSBDACSampleRate: Bool {
        didSet {
            userDefaults.set(matchUSBDACSampleRate, forKey: DefaultsKey.matchUSBDACSampleRate)
            engine.matchUSBDACSampleRate = matchUSBDACSampleRate
            telemetry.isUSBDACSampleRateMatching = matchUSBDACSampleRate
        }
    }

    @Published public var playbackRate: Double {
        didSet {
            let clamped = max(0.5, min(2.0, playbackRate))
            if abs(clamped - playbackRate) > 0.0001 {
                playbackRate = clamped
                return
            }
            userDefaults.set(playbackRate, forKey: DefaultsKey.playbackRate)
            engine.setPlaybackRate(playbackRate, preservePitch: preservePitch)
            syncEngineDSPStagesToTelemetry()
            updateSystemNowPlaying(includeArtwork: false, reloadWidget: false)
        }
    }

    @Published public var preservePitch: Bool {
        didSet {
            userDefaults.set(preservePitch, forKey: DefaultsKey.preservePitch)
            engine.setPlaybackRate(playbackRate, preservePitch: preservePitch)
        }
    }

    @Published public var abLoopStartSeconds: Double? = nil
    @Published public var abLoopEndSeconds: Double? = nil
    public var isABLoopActive: Bool {
        guard let a = abLoopStartSeconds, let b = abLoopEndSeconds else { return false }
        return b > a + 0.25
    }

    @Published public private(set) var currentTrackBookmarks: [TrackBookmark] = []

    @Published public var lyricsOffsetSeconds: Double = 0.0 {
        didSet {
            let clamped = max(-10.0, min(10.0, (lyricsOffsetSeconds * 20.0).rounded() / 20.0))
            if abs(clamped - lyricsOffsetSeconds) > 0.001 {
                lyricsOffsetSeconds = clamped
                return
            }
            persistCurrentTrackLyricsOffset()
        }
    }

    @Published public var gesturePreferences: MobileGesturePreferences {
        didSet {
            persistCodable(gesturePreferences, forKey: DefaultsKey.gesturePreferences)
        }
    }

    /// Opt-in privacy setting hiding song titles, artist names, and artwork on Lock Screen Live Activities & Widgets.
    @Published public var hideTrackTitleOnLockScreen: Bool {
        didSet {
            let key = WidgetNowPlayingSnapshot.hideLockScreenTrackTitleDefaultsKey
            userDefaults.set(hideTrackTitleOnLockScreen, forKey: key)
            UserDefaults(suiteName: MobileAppGroup.identifier)?.set(hideTrackTitleOnLockScreen, forKey: key)
            updateSystemNowPlaying(includeArtwork: false, reloadWidget: true)
        }
    }

    private var persistedLyricsOffsets: [String: Double] = [:]
    private var lastABLoopJumpWallTime: Date = .distantPast

    // MARK: - Wave M3 Multi-Queue Session Metadata & Queue Undo

    private struct QueueUndoSnapshot {
        let label: String
        let queue: [Track]
        let currentQueueIndex: Int
        let isShuffleEnabled: Bool
        let originalPositions: [Int]?
        let activeSavedQueueID: UUID?
    }

    private var savedQueueSessionStates: [String: SavedQueueSessionState] = [:]
    @Published public private(set) var queueUndoDescription: String? = nil
    private var lastQueueUndoSnapshot: QueueUndoSnapshot? = nil
    public var canUndoQueueMutation: Bool { lastQueueUndoSnapshot != nil }

    // MARK: - Additional Published UI State

    @Published public private(set) var playbackStatus: PlaybackStatus = .stopped
    @Published public var repeatMode: RepeatMode = .off
    @Published public private(set) var currentArtworkImage: UIImage?
    @Published public private(set) var artworkSeed: ArtworkColorSeed?
    @Published public private(set) var currentArtworkTintColor: Color?
    @Published public private(set) var isCurrentTrackLoved: Bool = false
    @Published public private(set) var currentLyrics: LyricsData = LyricsData()
    @Published public private(set) var parsedSyncedLyrics: [SyncedLyricLine] = []
    @Published public private(set) var isScanningLoudness: Bool = false
    @Published public private(set) var loudnessScanProgressText: String?
    @Published public private(set) var loudnessScannedCount: Int = 0
    @Published public private(set) var loudnessTotalNeedingScan: Int = 0

    // MARK: - Dependencies & Internal State

    public let engine: MobileAudioEngine
    private let database: LibraryDatabase?
    private let musicDirectoryURL: URL
    private let userDefaults: UserDefaults
    private let nowPlayingController: NowPlayingController
    private let loudnessScanner: MobileLoudnessBackgroundScanner?
    private let enableSystemIntegration: Bool
    private let logger = Logger(subsystem: "audio.sonokeep.mac", category: "MobilePlayback")

    // Play history & scrobble-free on-device play count threshold (30s or 50%)
    private var playSessionTrackID: UUID?
    private var playSessionAccumulatedSeconds: Double = 0.0
    private var playSessionLastTickWallTime: Date?
    private var playSessionHasRecordedPlay: Bool = false
    private var playSessionRecordedAt: Date?

    // Sleep timer state
    private var sleepTimerTargetDate: Date?
    private var sleepTimerTickTask: Task<Void, Never>?
    private var sleepFadeTriggered: Bool = false

    // Async asset loading & lifecycle observers
    private var assetLoadTask: Task<Void, Never>?
    private var persistSavedQueueTask: Task<Void, Never>?
    private var savedQueueSwitchGeneration: Int = 0
    private var currentWidgetArtworkPath: String?
    private var lastWidgetReloadDate: Date = .distantPast
    private var lastNowPlayingProgressPush: Date = .distantPast
    private var lifecycleObservers: [NSObjectProtocol] = []

    // MARK: - Initialization

    public init(
        database: LibraryDatabase? = nil,
        engine: MobileAudioEngine? = nil,
        musicDirectoryURL: URL = MobileAppGroup.musicDirectoryURL,
        userDefaults: UserDefaults = .standard,
        enableSystemIntegration: Bool = true
    ) {
        self.musicDirectoryURL = musicDirectoryURL
        self.userDefaults = userDefaults
        self.enableSystemIntegration = enableSystemIntegration

        if let injectedDB = database {
            self.database = injectedDB
        } else {
            self.database = try? LibraryDatabase(url: MobileAppGroup.databaseURL)
        }

        self.engine = engine ?? MobileAudioEngine(enableAudioSession: enableSystemIntegration)
        self.nowPlayingController = NowPlayingController()
        self.loudnessScanner = self.database.map { MobileLoudnessBackgroundScanner(database: $0) }

        // Restore persisted user settings (crossfade strictly OFF by default)
        if let data = userDefaults.data(forKey: DefaultsKey.perRouteEQ),
           let decoded = try? JSONDecoder().decode(PerRouteEQStore.self, from: data) {
            self.perRouteEQ = decoded
        } else {
            self.perRouteEQ = PerRouteEQStore()
        }

        if userDefaults.object(forKey: DefaultsKey.crossfadeEnabled) != nil {
            self.crossfadeEnabled = userDefaults.bool(forKey: DefaultsKey.crossfadeEnabled)
        } else {
            self.crossfadeEnabled = false
        }

        let storedXfadeDur = userDefaults.double(forKey: DefaultsKey.crossfadeDuration)
        self.crossfadeDurationSeconds = storedXfadeDur > 0 ? max(0.5, min(12.0, storedXfadeDur)) : 4.0

        if userDefaults.object(forKey: DefaultsKey.loudnessLevelling) != nil {
            self.loudnessLevellingEnabled = userDefaults.bool(forKey: DefaultsKey.loudnessLevelling)
        } else {
            self.loudnessLevellingEnabled = true
        }

        self.stereoMatrixSettings = Self.loadCodable(StereoMatrixSettings.self, from: userDefaults, key: DefaultsKey.stereoMatrix) ?? StereoMatrixSettings()
        self.convolutionSettings = Self.loadCodable(ConvolutionSettings.self, from: userDefaults, key: DefaultsKey.convolution) ?? ConvolutionSettings()
        self.transitionSettings = Self.loadCodable(TransitionIntelligenceSettings.self, from: userDefaults, key: DefaultsKey.transitionIntelligence) ?? TransitionIntelligenceSettings()
        if userDefaults.object(forKey: DefaultsKey.matchUSBDACSampleRate) != nil {
            self.matchUSBDACSampleRate = userDefaults.bool(forKey: DefaultsKey.matchUSBDACSampleRate)
        } else {
            self.matchUSBDACSampleRate = true
        }
        let storedRate = userDefaults.double(forKey: DefaultsKey.playbackRate)
        self.playbackRate = (storedRate >= 0.5 && storedRate <= 2.0) ? storedRate : 1.0
        if userDefaults.object(forKey: DefaultsKey.preservePitch) != nil {
            self.preservePitch = userDefaults.bool(forKey: DefaultsKey.preservePitch)
        } else {
            self.preservePitch = true
        }
        self.gesturePreferences = Self.loadCodable(MobileGesturePreferences.self, from: userDefaults, key: DefaultsKey.gesturePreferences) ?? .default
        let privacyKey = WidgetNowPlayingSnapshot.hideLockScreenTrackTitleDefaultsKey
        if let groupDefaults = UserDefaults(suiteName: MobileAppGroup.identifier),
           groupDefaults.object(forKey: privacyKey) != nil {
            self.hideTrackTitleOnLockScreen = groupDefaults.bool(forKey: privacyKey)
        } else {
            self.hideTrackTitleOnLockScreen = userDefaults.bool(forKey: privacyKey)
        }
        self.persistedLyricsOffsets = Self.loadCodable([String: Double].self, from: userDefaults, key: DefaultsKey.lyricsOffsets) ?? [:]
        self.savedQueueSessionStates = Self.loadCodable([String: SavedQueueSessionState].self, from: userDefaults, key: DefaultsKey.savedQueueSessionStates) ?? [:]

        // Sync initial engine config
        self.engine.crossfadeEnabled = self.crossfadeEnabled
        self.engine.crossfadeDurationSeconds = self.crossfadeDurationSeconds
        self.engine.matchUSBDACSampleRate = self.matchUSBDACSampleRate
        self.engine.transitionIntelligenceSettings = self.transitionSettings
        self.engine.applyStereoMatrixSettings(self.stereoMatrixSettings)
        self.engine.applyConvolutionSettings(self.convolutionSettings)
        if let storedIRPath = self.convolutionSettings.impulseFilePath,
           let resolvedURL = Self.resolveImpulseURL(for: storedIRPath),
           FileManager.default.fileExists(atPath: resolvedURL.path) {
            self.loadedImpulseInfo = try? self.engine.loadImpulseResponse(at: resolvedURL)
        }
        self.engine.setPlaybackRate(self.playbackRate, preservePitch: self.preservePitch)
        self.telemetry = MobilePlaybackTelemetry(
            outputRouteName: self.engine.currentRouteName,
            outputRouteKind: self.engine.currentRouteKind,
            outputSampleRateHz: self.engine.configuredSampleRateHz,
            audioSessionSampleRateHz: self.engine.audioSessionReportedSampleRateHz,
            activeDSPStages: self.engine.activeDSPStageLabels(),
            isUSBDACSampleRateMatching: self.matchUSBDACSampleRate
        )

        wireEngineCallbacks()
        syncReplayGainSettingsToEngine()
        applyActiveRouteEQToEngine()

        if enableSystemIntegration {
            wireRemoteCommands()
            installLifecycleObservers()
            if let db = self.database {
                MobileLoudnessBackgroundScanner.registerBackgroundTask { db }
            }
        }

        Task { @MainActor [weak self] in
            await self?.refreshSavedQueues()
        }
    }

    deinit {
        sleepTimerTickTask?.cancel()
        assetLoadTask?.cancel()
        for obs in lifecycleObservers {
            NotificationCenter.default.removeObserver(obs)
        }
    }

    // MARK: - Core Playback Actions (`MobilePlaybackControlling`)

    public func play(tracks: [Track], startingAt index: Int) async {
        guard !tracks.isEmpty else { return }
        let safeIndex = max(0, min(tracks.count - 1, index))

        await finalizePlaySessionDurationIfNeeded()
        await persistActiveSavedQueueSnapshotIfNeeded()

        // Starting an explicit new queue replaces the active saved queue selection
        // (existing saved queues remain intact in SQLite).
        savedQueueSwitchGeneration += 1
        activeSavedQueueID = nil
        isShuffleEnabled = false
        originalPositions = nil
        queue = tracks
        currentQueueIndex = safeIndex
        lastPlaybackError = nil

        await startPlayingCurrentQueueIndex(startAtSeconds: 0.0, startPaused: false)
    }

    public func playQueueIndex(_ index: Int) async {
        guard queue.indices.contains(index) else { return }
        await finalizePlaySessionDurationIfNeeded()
        currentQueueIndex = index
        lastPlaybackError = nil
        await startPlayingCurrentQueueIndex(startAtSeconds: 0.0, startPaused: false)
    }

    public func togglePlayPause() {
        if isPlaying {
            pausePlayback()
        } else if currentTrack != nil {
            resumePlayback()
        } else if queue.indices.contains(currentQueueIndex) {
            Task { @MainActor in
                await startPlayingCurrentQueueIndex(startAtSeconds: currentTime, startPaused: false)
            }
        }
    }

    public func pausePlayback() {
        recordListeningWallClockTick()
        let engineStatusBefore = engine.status
        engine.pause()
        isPlaying = false
        playbackStatus = currentTrack == nil ? .stopped : .paused
        if engine.status == engineStatusBefore {
            updateSystemNowPlaying(includeArtwork: false, reloadWidget: true)
        }
        Task { @MainActor in
            await persistActiveSavedQueueSnapshotIfNeeded()
        }
    }

    public func resumePlayback() {
        guard currentTrack != nil else { return }
        if playbackStatus == .stopped || engine.status == .stopped {
            if queue.indices.contains(currentQueueIndex) {
                Task { @MainActor in
                    await startPlayingCurrentQueueIndex(startAtSeconds: 0.0, startPaused: false)
                }
            }
            return
        }
        playSessionLastTickWallTime = Date()
        let engineStatusBefore = engine.status
        engine.resume()
        isPlaying = true
        playbackStatus = .playing
        if engine.status == engineStatusBefore {
            updateSystemNowPlaying(includeArtwork: false, reloadWidget: true)
        }
    }

    public func nextTrack() async {
        guard !queue.isEmpty else { return }
        await finalizePlaySessionDurationIfNeeded()

        if currentQueueIndex + 1 < queue.count {
            currentQueueIndex += 1
            await startPlayingCurrentQueueIndex(startAtSeconds: 0.0, startPaused: false)
        } else if repeatMode == .all {
            currentQueueIndex = 0
            await startPlayingCurrentQueueIndex(startAtSeconds: 0.0, startPaused: false)
        } else {
            stopPlayback()
        }
    }

    public func previousTrack() async {
        guard !queue.isEmpty else { return }
        // Standard player convention: > 3 seconds in restarts the current song
        if currentTime > 3.0 {
            seek(to: 0.0)
            return
        }

        await finalizePlaySessionDurationIfNeeded()

        if currentQueueIndex > 0 {
            currentQueueIndex -= 1
            await startPlayingCurrentQueueIndex(startAtSeconds: 0.0, startPaused: false)
        } else if repeatMode == .all {
            currentQueueIndex = queue.count - 1
            await startPlayingCurrentQueueIndex(startAtSeconds: 0.0, startPaused: false)
        } else {
            seek(to: 0.0)
        }
    }

    public func seek(to seconds: Double) {
        guard currentTrack != nil else { return }
        let clamped = max(0.0, min(duration > 0 ? duration : seconds, seconds))
        // Record listening up to seek point so seeking forward cannot inflate play duration
        recordListeningWallClockTick()
        currentTime = clamped
        engine.seek(to: clamped)
        if enableSystemIntegration {
            nowPlayingController.updatePlaybackProgress(elapsedSeconds: clamped, status: playbackStatus)
        }
    }

    public func stopPlayback() {
        recordListeningWallClockTick()
        let trackID = playSessionTrackID
        let playedAt = playSessionRecordedAt
        let accum = playSessionAccumulatedSeconds
        if let trackID, let playedAt, playSessionHasRecordedPlay {
            Task { [database] in
                try? await database?.updateLatestPlayDuration(trackID: trackID, playedAt: playedAt, durationPlayed: accum)
            }
        }
        resetPlaySession(for: nil)

        engine.stop()
        isPlaying = false
        playbackStatus = .stopped
        currentTime = 0.0
        cancelSleepTimer()
        updateSystemNowPlaying(includeArtwork: false, reloadWidget: true)
    }

    // MARK: - Obedient Queue Editing (Strict User Order, Zero Auto-Insertion)

    public func enqueueNext(_ tracks: [Track]) {
        guard !tracks.isEmpty else { return }
        if queue.isEmpty {
            queue = tracks
            currentQueueIndex = 0
            return
        }
        let insertIndex = min(queue.count, currentQueueIndex + 1)
        if var positions = originalPositions {
            let start = positions[currentQueueIndex] + 1
            for index in positions.indices where positions[index] >= start {
                positions[index] += tracks.count
            }
            positions.insert(contentsOf: start..<(start + tracks.count), at: insertIndex)
            originalPositions = positions
        }
        queue.insert(contentsOf: tracks, at: insertIndex)
        refreshPreloadedNextTrack()
        persistActiveSavedQueueSnapshotAsync()
    }

    public func enqueueLast(_ tracks: [Track]) {
        guard !tracks.isEmpty else { return }
        let wasAtLastTrack = (currentQueueIndex == queue.count - 1)
        if let last = originalPositions?.max() {
            originalPositions?.append(contentsOf: (last + 1)...(last + tracks.count))
        }
        queue.append(contentsOf: tracks)
        if queue.count == tracks.count {
            currentQueueIndex = 0
        } else if wasAtLastTrack {
            refreshPreloadedNextTrack()
        }
        persistActiveSavedQueueSnapshotAsync()
    }

    public func moveQueueItem(from source: IndexSet, to destination: Int) {
        guard !source.isEmpty, let last = source.last, last < queue.count,
              (0...queue.count).contains(destination) else { return }
        captureQueueUndoSnapshot(label: "Reorder Queue")
        let previousNextID = nextTrackCandidate()?.id
        // Moving duplicate tracks must follow the playing occurrence, even when
        // it is part of a discontiguous selection.
        let insertion = destination - source.count(in: 0..<destination)
        let preceding = source.count(in: 0..<currentQueueIndex)
        if source.contains(currentQueueIndex) {
            currentQueueIndex = insertion + preceding
        } else {
            let shifted = currentQueueIndex - preceding
            currentQueueIndex = shifted + (shifted >= insertion ? source.count : 0)
        }
        originalPositions?.move(fromOffsets: source, toOffset: destination)
        queue.move(fromOffsets: source, toOffset: destination)

        if nextTrackCandidate()?.id != previousNextID {
            refreshPreloadedNextTrack()
        }
        persistActiveSavedQueueSnapshotAsync()
    }

    public func removeQueueItem(at offsets: IndexSet) {
        guard let last = offsets.last, last < queue.count else { return }
        captureQueueUndoSnapshot(label: offsets.count == 1 ? "Remove Song" : "Remove \(offsets.count) Songs")
        let removingCurrent = offsets.contains(currentQueueIndex)
        let removedBeforeCurrent = offsets.filter { $0 < currentQueueIndex }.count
        let previousNextID = nextTrackCandidate()?.id

        originalPositions?.remove(atOffsets: offsets)
        queue.remove(atOffsets: offsets)
        if queue.count < 2 {
            originalPositions = nil
            isShuffleEnabled = false
        }

        if queue.isEmpty {
            clearQueue()
            return
        }

        if removingCurrent {
            let nextIndex = min(currentQueueIndex - removedBeforeCurrent, queue.count - 1)
            currentQueueIndex = max(0, nextIndex)
            let wasPlaying = isPlaying
            Task { @MainActor in
                await startPlayingCurrentQueueIndex(startAtSeconds: 0.0, startPaused: !wasPlaying)
            }
        } else {
            currentQueueIndex = max(0, min(queue.count - 1, currentQueueIndex - removedBeforeCurrent))
            if nextTrackCandidate()?.id != previousNextID {
                refreshPreloadedNextTrack()
            }
        }
        persistActiveSavedQueueSnapshotAsync()
    }

    public func removeTracks(withIDs ids: Set<UUID>) {
        guard !ids.isEmpty else { return }
        if !queue.isEmpty {
            let offsets = IndexSet(queue.indices.filter { ids.contains(queue[$0].id) })
            if !offsets.isEmpty {
                removeQueueItem(at: offsets)
                return
            }
        }
        if let current = currentTrack, ids.contains(current.id) {
            clearQueue()
        }
    }

    public func clearQueue() {
        if !queue.isEmpty {
            captureQueueUndoSnapshot(label: "Clear Queue")
        }
        savedQueueSwitchGeneration += 1
        persistSavedQueueTask?.cancel()
        persistSavedQueueTask = nil
        assetLoadTask?.cancel()
        currentArtworkImage = nil
        artworkSeed = nil
        currentArtworkTintColor = nil
        currentWidgetArtworkPath = nil
        currentLyrics = LyricsData()
        parsedSyncedLyrics = []
        isCurrentTrackLoved = false
        lastPlaybackError = nil
        originalPositions = nil
        isShuffleEnabled = false
        queue = []
        currentQueueIndex = 0
        currentTrack = nil
        duration = 0
        activeSavedQueueID = nil
        stopPlayback()
    }

    // MARK: - Musicolet-Style Saved Queues (Persisted in SQLite `saved_queues`)

    public func clearQueueError() { queueError = nil }

    public func refreshSavedQueues() async {
        guard let database else { return }
        do {
            savedQueues = try await database.fetchSavedQueues()
            if let id = activeSavedQueueID, !savedQueues.contains(where: { $0.id == id }) {
                activeSavedQueueID = nil
            }
        } catch {
            queueError = "Couldn’t load saved queues. Try again."
        }
    }

    public func saveCurrentQueue(named name: String) async {
        guard !queue.isEmpty else { return }
        queueError = nil
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let finalName = trimmed.isEmpty ? "Saved Queue" : trimmed
        let snapshot = SavedQueue(
            id: UUID(),
            name: finalName,
            trackIDs: queue.map(\.id),
            currentIndex: max(0, min(max(0, queue.count - 1), currentQueueIndex)),
            currentPositionSeconds: max(0.0, currentTime),
            updatedAt: Date()
        )
        if let database {
            do {
                try await database.upsertSavedQueue(snapshot)
            } catch {
                queueError = "Couldn’t save this queue. Your current queue is unchanged."
                return
            }
            await refreshSavedQueues()
        } else {
            inMemorySavedTracks[snapshot.id] = queue
            savedQueues.insert(snapshot, at: 0)
        }
        saveSessionState(
            SavedQueueSessionState(
                isShuffleEnabled: isShuffleEnabled,
                repeatMode: repeatMode,
                originalPositions: originalPositions
            ),
            forSavedQueueID: snapshot.id
        )
        if snapshot.trackIDs == queue.map(\.id) { activeSavedQueueID = snapshot.id }
    }

    public func switchToSavedQueue(_ id: UUID) async {
        await switchToSavedQueue(id, preservePauseState: true)
    }

    /// Switches to a persisted saved queue while preserving its shuffle, repeat, original order,
    /// and (when `preservePauseState` is true) keeping playback paused if the user was already paused (H11).
    public func switchToSavedQueue(_ id: UUID, preservePauseState: Bool) async {
        let wasPaused = (playbackStatus == .paused)
        savedQueueSwitchGeneration += 1
        let generation = savedQueueSwitchGeneration
        queueError = nil
        await persistActiveSavedQueueSnapshotIfNeeded()
        guard generation == savedQueueSwitchGeneration else { return }

        let saved: SavedQueue
        let resolvedTracks: [Track]
        do {
            let target: SavedQueue?
            if let database {
                target = try await database.fetchSavedQueue(id: id)
            } else {
                target = savedQueues.first(where: { $0.id == id })
            }
            guard generation == savedQueueSwitchGeneration else { return }
            guard let target else {
                queueError = "This saved queue no longer exists."
                await refreshSavedQueues()
                return
            }
            saved = target
            // fetchTracks preserves both order and repeated recordings, omitting missing files.
            if let database {
                resolvedTracks = try await database.fetchTracks(ids: saved.trackIDs, includeBlobs: false)
            } else {
                resolvedTracks = inMemorySavedTracks[id] ?? []
            }
            guard generation == savedQueueSwitchGeneration else { return }
        } catch {
            if generation == savedQueueSwitchGeneration {
                queueError = "Couldn't load this queue. Try again."
            }
            return
        }
        guard !resolvedTracks.isEmpty, !saved.trackIDs.isEmpty else {
            queueError = "None of the songs in this queue are in your library."
            return
        }
        await finalizePlaySessionDurationIfNeeded()
        guard generation == savedQueueSwitchGeneration else { return }
        let available = Set(resolvedTracks.map(\.id))
        let savedIndex = min(max(0, saved.currentIndex), saved.trackIDs.count - 1)
        let preceding = saved.trackIDs.prefix(savedIndex).filter { available.contains($0) }.count
        let restoredPosition = available.contains(saved.trackIDs[savedIndex])
            ? max(0.0, saved.currentPositionSeconds) : 0

        let restoredSession = sessionState(forSavedQueue: saved.id)
        activeSavedQueueID = saved.id
        if restoredSession.isShuffleEnabled,
           let savedPositions = restoredSession.originalPositions,
           savedPositions.count == resolvedTracks.count {
            originalPositions = savedPositions
            isShuffleEnabled = true
        } else {
            originalPositions = nil
            isShuffleEnabled = restoredSession.isShuffleEnabled && resolvedTracks.count > 1
        }
        repeatMode = restoredSession.repeatMode
        queue = resolvedTracks
        currentQueueIndex = min(preceding, resolvedTracks.count - 1)
        currentTime = restoredPosition
        lastPlaybackError = nil

        await startPlayingCurrentQueueIndex(
            startAtSeconds: restoredPosition,
            startPaused: preservePauseState && wasPaused
        )
    }

    public func sessionState(forSavedQueue id: UUID) -> SavedQueueSessionState {
        savedQueueSessionStates[id.uuidString] ?? SavedQueueSessionState()
    }

    /// Resolves tracks inside a saved queue without switching playback, for multi-queue preview cards.
    public func previewTracks(forSavedQueue id: UUID, limit: Int = 25) async -> [Track] {
        guard let saved = savedQueues.first(where: { $0.id == id }) else { return [] }
        let requested = Array(saved.trackIDs.prefix(max(1, limit)))
        if let database {
            return (try? await database.fetchTracks(ids: requested, includeBlobs: false)) ?? []
        }
        return Array((inMemorySavedTracks[id] ?? []).prefix(max(1, limit)))
    }

    /// Appends a track to another saved queue without interrupting current playback.
    public func copyTrack(_ track: Track, toSavedQueue queueID: UUID) async {
        guard var target = savedQueues.first(where: { $0.id == queueID }) else { return }
        target.trackIDs.append(track.id)
        target.updatedAt = Date()
        if let database {
            do {
                try await database.upsertSavedQueue(target)
                await refreshSavedQueues()
            } catch {
                queueError = "Couldn't add song to \"\(target.name)\"."
            }
        } else if let idx = savedQueues.firstIndex(where: { $0.id == queueID }) {
            savedQueues[idx] = target
            inMemorySavedTracks[queueID, default: []].append(track)
        }
    }

    /// Moves a song from the active queue into another saved queue (with Undo support).
    public func moveQueueTrack(at index: Int, toSavedQueue queueID: UUID) async {
        guard queue.indices.contains(index), queueID != activeSavedQueueID else { return }
        let track = queue[index]
        await copyTrack(track, toSavedQueue: queueID)
        guard queueError == nil else { return }
        removeQueueItem(at: IndexSet(integer: index))
    }

    public func undoLastQueueMutation() {
        guard let snap = lastQueueUndoSnapshot else { return }
        lastQueueUndoSnapshot = nil
        queueUndoDescription = nil
        let previousCurrentID = currentTrack?.id
        queue = snap.queue
        currentQueueIndex = max(0, min(max(0, snap.queue.count - 1), snap.currentQueueIndex))
        isShuffleEnabled = snap.isShuffleEnabled
        originalPositions = snap.originalPositions
        activeSavedQueueID = snap.activeSavedQueueID
        if let restoredTrack = queue.indices.contains(currentQueueIndex) ? queue[currentQueueIndex] : nil,
           restoredTrack.id != previousCurrentID {
            let wasPlaying = isPlaying
            Task { @MainActor in
                await startPlayingCurrentQueueIndex(startAtSeconds: 0.0, startPaused: !wasPlaying)
            }
        } else {
            refreshPreloadedNextTrack()
        }
        persistActiveSavedQueueSnapshotAsync()
    }

    private func captureQueueUndoSnapshot(label: String) {
        lastQueueUndoSnapshot = QueueUndoSnapshot(
            label: label,
            queue: queue,
            currentQueueIndex: currentQueueIndex,
            isShuffleEnabled: isShuffleEnabled,
            originalPositions: originalPositions,
            activeSavedQueueID: activeSavedQueueID
        )
        queueUndoDescription = label
    }

    private func saveSessionState(_ state: SavedQueueSessionState, forSavedQueueID id: UUID) {
        savedQueueSessionStates[id.uuidString] = state
        persistCodable(savedQueueSessionStates, forKey: DefaultsKey.savedQueueSessionStates)
    }

    public func renameSavedQueue(_ id: UUID, to newName: String) async {
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        queueError = nil
        if let database {
            do {
                let renamed = try await database.renameSavedQueue(id: id, to: trimmed)
                if !renamed {
                    queueError = "This saved queue no longer exists."
                }
                await refreshSavedQueues()
            } catch {
                queueError = "Couldn’t rename this queue. Try again."
            }
        } else if let index = savedQueues.firstIndex(where: { $0.id == id }) {
            savedQueues[index].name = trimmed
            savedQueues[index].updatedAt = Date()
        }
    }

    public func deleteSavedQueue(_ id: UUID) async {
        queueError = nil
        if activeSavedQueueID == id {
            persistSavedQueueTask?.cancel()
            persistSavedQueueTask = nil
        }
        do {
            try await database?.deleteSavedQueue(id: id)
        } catch {
            queueError = "Couldn't delete this saved queue. Try again."
            return
        }
        if activeSavedQueueID == id {
            persistSavedQueueTask?.cancel()
            persistSavedQueueTask = nil
            activeSavedQueueID = nil
        }
        savedQueues.removeAll { $0.id == id }
        inMemorySavedTracks[id] = nil
        savedQueueSessionStates.removeValue(forKey: id.uuidString)
        persistCodable(savedQueueSessionStates, forKey: DefaultsKey.savedQueueSessionStates)
    }

    // MARK: - Per-Route & Per-Device EQ Helpers (with Compare A/B & Undo)

    public var activeEQSettings: EQSettings {
        perRouteEQ.settings(for: telemetry.outputRouteKind, deviceName: telemetry.outputRouteName)
    }

    public func hasDeviceEQOverride(for deviceName: String?) -> Bool {
        perRouteEQ.hasDeviceOverride(for: deviceName)
    }

    public func setUseDeviceEQOverride(
        _ enabled: Bool,
        forDeviceName deviceName: String,
        fallbackRoute: AudioOutputRouteKind
    ) {
        recordEQUndoSnapshot()
        var updated = perRouteEQ
        if enabled {
            if !updated.hasDeviceOverride(for: deviceName) {
                let seed = updated.settings(for: fallbackRoute)
                updated.setSettings(seed, forDeviceName: deviceName)
            }
        } else {
            updated.removeDeviceOverride(forDeviceName: deviceName)
        }
        perRouteEQ = updated
    }

    public func updateEQSettings(
        _ settings: EQSettings,
        for route: AudioOutputRouteKind,
        deviceName: String? = nil
    ) {
        recordEQUndoSnapshot()
        var updated = perRouteEQ
        if let deviceName, updated.hasDeviceOverride(for: deviceName) {
            updated.setSettings(settings, forDeviceName: deviceName)
        } else {
            updated.setSettings(settings, for: route)
        }
        perRouteEQ = updated
    }

    public func applyEQPreset(
        _ preset: EQPreset,
        for route: AudioOutputRouteKind,
        deviceName: String? = nil
    ) {
        var current = perRouteEQ.settings(for: route, deviceName: deviceName)
        current.presetID = preset.id
        current.preampDb = preset.preampDb
        current.graphicGainsDb = preset.graphicGainsDb
        current.parametricBands = preset.parametricBands
        updateEQSettings(current, for: route, deviceName: deviceName)
    }

    public func resetEQSettings(for route: AudioOutputRouteKind, deviceName: String? = nil) {
        recordEQUndoSnapshot()
        var updated = perRouteEQ
        if let deviceName, updated.hasDeviceOverride(for: deviceName) {
            updated.setSettings(.flat, forDeviceName: deviceName)
        } else {
            updated.reset(for: route)
        }
        perRouteEQ = updated
    }

    public func undoLastEQChange() {
        guard let previous = eqUndoHistory.popLast() else { return }
        perRouteEQ = previous
    }

    private func recordEQUndoSnapshot() {
        if eqUndoHistory.last != perRouteEQ {
            eqUndoHistory.append(perRouteEQ)
            if eqUndoHistory.count > 24 {
                eqUndoHistory.removeFirst(eqUndoHistory.count - 24)
            }
        }
    }

    // MARK: - Convolution Impulse Response Loader

    public func loadImpulseResponse(from url: URL) async throws {
        let accessed = url.startAccessingSecurityScopedResource()
        defer { if accessed { url.stopAccessingSecurityScopedResource() } }

        // Copy into app-owned ImpulseResponses folder so reloads survive sandbox restarts.
        let irDir = MobileAppGroup.containerURL.appendingPathComponent("ImpulseResponses", isDirectory: true)
        try FileManager.default.createDirectory(at: irDir, withIntermediateDirectories: true)
        let safeName = url.lastPathComponent.isEmpty ? "impulse.wav" : url.lastPathComponent
        let destURL = irDir.appendingPathComponent(safeName)
        if url.standardizedFileURL != destURL.standardizedFileURL {
            if FileManager.default.fileExists(atPath: destURL.path) {
                try FileManager.default.removeItem(at: destURL)
            }
            try FileManager.default.copyItem(at: url, to: destURL)
        }

        let info = try engine.loadImpulseResponse(at: destURL)
        loadedImpulseInfo = info
        var updated = convolutionSettings
        updated.isEnabled = true
        // Store container-relative path so iOS sandbox container UUID changes never break saved IRs.
        updated.impulseFilePath = "ImpulseResponses/\(safeName)"
        updated.impulseDisplayName = info.displayName
        updated.sourceSampleRateHz = Int(info.originalSampleRate.rounded())
        updated.sourceChannelCount = info.channelCount
        updated.sourceFrameCount = info.frameCount
        convolutionSettings = updated
    }

    /// Resolves either a container-relative IR path (`ImpulseResponses/foo.wav`) or a legacy absolute path.
    public static func resolveImpulseURL(for storedPath: String) -> URL? {
        let trimmed = storedPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if !trimmed.hasPrefix("/") {
            return MobileAppGroup.containerURL.appendingPathComponent(trimmed)
        }
        if FileManager.default.fileExists(atPath: trimmed) {
            return URL(fileURLWithPath: trimmed)
        }
        let filename = URL(fileURLWithPath: trimmed).lastPathComponent
        guard !filename.isEmpty else { return nil }
        return MobileAppGroup.containerURL
            .appendingPathComponent("ImpulseResponses", isDirectory: true)
            .appendingPathComponent(filename)
    }

    public func clearImpulseResponse() {
        engine.clearImpulseResponse()
        loadedImpulseInfo = nil
        var updated = convolutionSettings
        updated.isEnabled = false
        updated.impulseFilePath = nil
        updated.impulseDisplayName = ""
        updated.sourceSampleRateHz = 0
        updated.sourceChannelCount = 0
        updated.sourceFrameCount = 0
        convolutionSettings = updated
    }

    // MARK: - Skip ±N, A-B Loop, Track Bookmarks & Lyrics Offset / LRC Sync

    public func skipForward(seconds: Double = 15.0) {
        guard currentTrack != nil else { return }
        let target = min(duration > 0 ? duration : currentTime + seconds, currentTime + max(1.0, seconds))
        seek(to: target)
    }

    public func skipBackward(seconds: Double = 15.0) {
        guard currentTrack != nil else { return }
        let target = max(0.0, currentTime - max(1.0, seconds))
        seek(to: target)
    }

    public func setABLoopStart(at seconds: Double? = nil) {
        let point = max(0.0, seconds ?? currentTime)
        abLoopStartSeconds = point
        if let end = abLoopEndSeconds, end <= point + 0.25 {
            abLoopEndSeconds = nil
        }
    }

    public func setABLoopEnd(at seconds: Double? = nil) {
        let point = max(0.0, seconds ?? currentTime)
        if abLoopStartSeconds == nil {
            abLoopStartSeconds = 0.0
        }
        guard let start = abLoopStartSeconds, point > start + 0.25 else { return }
        abLoopEndSeconds = point
        if currentTime >= point {
            seek(to: start)
        }
    }

    public func clearABLoop() {
        abLoopStartSeconds = nil
        abLoopEndSeconds = nil
    }

    public func refreshBookmarksForCurrentTrack() async {
        guard let track = currentTrack, let database else {
            currentTrackBookmarks = []
            return
        }
        let fetched = (try? await database.fetchBookmarks(
            forTrackID: track.id,
            trackPath: track.filePath,
            cueSheetPath: track.cueSheetPath,
            cueTrackNumber: track.cueTrackNumber
        )) ?? []
        if currentTrack?.id == track.id {
            currentTrackBookmarks = fetched
        }
    }

    @discardableResult
    public func addBookmark(name: String? = nil, at seconds: Double? = nil) async -> TrackBookmark? {
        guard let track = currentTrack else { return nil }
        let pos = max(0.0, seconds ?? currentTime)
        let label = name?.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedName = (label?.isEmpty == false)
            ? label!
            : "Bookmark at \(SleepTimerSheet.formatCountdown(pos))"
        let bookmark = TrackBookmark(
            trackID: track.id,
            trackPath: track.filePath,
            cueSheetPath: track.cueSheetPath,
            cueTrackNumber: track.cueTrackNumber,
            positionSeconds: pos,
            name: resolvedName
        )
        if let database {
            try? await database.upsertBookmark(bookmark)
            await refreshBookmarksForCurrentTrack()
        } else {
            currentTrackBookmarks.append(bookmark)
            currentTrackBookmarks.sort { $0.positionSeconds < $1.positionSeconds }
        }
        MobileHaptics.selectionConfirmed()
        return bookmark
    }

    public func deleteBookmark(_ bookmark: TrackBookmark) async {
        if let database {
            try? await database.deleteBookmark(id: bookmark.id)
            await refreshBookmarksForCurrentTrack()
        } else {
            currentTrackBookmarks.removeAll { $0.id == bookmark.id }
        }
    }

    public func jumpToBookmark(_ bookmark: TrackBookmark) {
        seek(to: bookmark.positionSeconds)
    }

    public func nudgeLyricsOffset(by delta: Double) {
        lyricsOffsetSeconds = max(-10.0, min(10.0, lyricsOffsetSeconds + delta))
    }

    public func resetLyricsOffset() {
        lyricsOffsetSeconds = 0.0
    }

    /// Saves a tap-synced LRC sidecar next to the track and updates the live lyrics view immediately.
    public func saveSyncedLRC(_ lrcText: String, for track: Track) async throws {
        let trackURL = URL(fileURLWithPath: track.filePath)
        let lrcURL = trackURL.deletingPathExtension().appendingPathExtension("lrc")
        try lrcText.write(to: lrcURL, atomically: true, encoding: .utf8)

        if currentTrack?.id == track.id {
            let parsed = LyricsManager.parseLRC(lrcText).lines
            currentLyrics = LyricsData(
                plainText: currentLyrics.plainText,
                syncedLRC: lrcText,
                source: "sidecar .lrc"
            )
            parsedSyncedLyrics = parsed
        }
    }

    /// Applies a route change (automatically triggered by `AVAudioSession.routeChangeNotification`
    /// and directly callable from tests).
    public func handleRouteChange(kind: AudioOutputRouteKind, name: String) {
        telemetry.outputRouteKind = kind
        telemetry.outputRouteName = name
        telemetry.outputSampleRateHz = engine.configuredSampleRateHz
        telemetry.audioSessionSampleRateHz = engine.audioSessionReportedSampleRateHz
        applyActiveRouteEQToEngine()
    }

    // MARK: - Love, Rating & Repeat Mode

    public func toggleLoveCurrentTrack() async {
        guard var track = currentTrack else { return }
        let previousLoved = isCurrentTrackLoved
        let newLoved = !previousLoved
        isCurrentTrackLoved = newLoved
        track.isLoved = newLoved
        currentTrack = track
        for index in queue.indices where queue[index].id == track.id {
            queue[index].isLoved = newLoved
        }
        if let database {
            do {
                try await database.setLoved(trackID: track.id, isLoved: newLoved)
                NotificationCenter.default.post(
                    name: .sonoKeepMobileTrackMetadataDidChange,
                    object: self,
                    userInfo: [
                        MobileTrackDeltaUserInfoKey.trackID: track.id,
                        MobileTrackDeltaUserInfoKey.isLoved: newLoved
                    ]
                )
            } catch {
                isCurrentTrackLoved = previousLoved
                if var current = currentTrack, current.id == track.id {
                    current.isLoved = previousLoved
                    currentTrack = current
                }
                for index in queue.indices where queue[index].id == track.id {
                    queue[index].isLoved = previousLoved
                }
                lastPlaybackError = UserFacingErrorFormatter.format(
                    error,
                    fallback: "Couldn't update loved status. Try again."
                )
                MobileHaptics.error()
                updateSystemNowPlaying(includeArtwork: false, reloadWidget: false)
                return
            }
        }
        updateSystemNowPlaying(includeArtwork: false, reloadWidget: false)
    }

    public func setRatingForCurrentTrack(_ rating: Int) async {
        guard var track = currentTrack else { return }
        let clamped = max(0, min(100, rating))
        track.rating = clamped
        currentTrack = track
        for index in queue.indices where queue[index].id == track.id {
            queue[index].rating = clamped
        }
        if let database {
            try? await database.setRating(trackID: track.id, rating: clamped)
            NotificationCenter.default.post(
                name: .sonoKeepMobileTrackMetadataDidChange,
                object: self,
                userInfo: [
                    MobileTrackDeltaUserInfoKey.trackID: track.id,
                    MobileTrackDeltaUserInfoKey.rating: clamped
                ]
            )
        }
    }

    public func cycleRepeatMode() {
        switch repeatMode {
        case .off: repeatMode = .all
        case .all: repeatMode = .one
        case .one: repeatMode = .off
        }
        refreshPreloadedNextTrack()
    }

    /// Toggles obedient shuffle on the active queue without interrupting the currently playing track.
    public func toggleShuffle() {
        guard queue.count > 1 else { return }
        if let positions = originalPositions {
            let order = queue.indices.sorted { positions[$0] < positions[$1] }
            let playing = order.firstIndex(of: currentQueueIndex) ?? 0
            queue = order.map { queue[$0] }
            currentQueueIndex = playing
            originalPositions = nil
            isShuffleEnabled = false
        } else {
            var positions = Array(queue.indices)
            let upcoming = min(queue.count, currentQueueIndex + 1)
            positions[upcoming...].shuffle()
            originalPositions = positions
            queue = positions.map { queue[$0] }
            isShuffleEnabled = true
        }
        refreshPreloadedNextTrack()
        persistActiveSavedQueueSnapshotAsync()
    }

    /// Keeps playback controller's in-memory track snapshots synchronized after library tag or love edits.
    public func syncUpdatedTrack(_ updated: Track) {
        if currentTrack?.id == updated.id {
            currentTrack = updated
            isCurrentTrackLoved = updated.isLoved
            if updated.artworkHash == nil {
                currentArtworkImage = nil
                currentArtworkTintColor = nil
                currentWidgetArtworkPath = nil
            }
            loadArtworkAndLyricsAsync(for: updated)
            updateSystemNowPlaying(
                includeArtwork: updated.artworkHash == nil,
                artworkData: nil,
                reloadWidget: true
            )
        }
        for idx in queue.indices where queue[idx].id == updated.id {
            queue[idx] = updated
        }
    }

    // MARK: - Sleep Timer (Presets, Custom Minutes, and "End of this song")

    public func setSleepTimer(minutes: Int?) {
        sleepTimerTickTask?.cancel()
        sleepTimerTickTask = nil
        sleepFadeTriggered = false
        sleepTimerEndOfSong = false
        engine.cancelSleepFadeOut()

        guard let minutes, minutes > 0 else {
            sleepTimerTargetDate = nil
            sleepTimerRemainingSeconds = nil
            isSleepTimerTimedActive = false
            sleepTimerMode = .off
            refreshPreloadedNextTrack()
            return
        }

        let seconds = Double(minutes) * 60.0
        let target = Date().addingTimeInterval(seconds)
        sleepTimerTargetDate = target
        sleepTimerRemainingSeconds = seconds
        isSleepTimerTimedActive = true
        sleepTimerMode = .timed
        refreshPreloadedNextTrack()

        sleepTimerTickTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard let self, let targetDate = self.sleepTimerTargetDate else { break }
                let remaining = max(0.0, targetDate.timeIntervalSinceNow)
                self.sleepTimerRemainingSeconds = remaining

                // Trigger smooth 5-second fade out right before countdown hits zero
                if remaining <= 5.0 && !self.sleepFadeTriggered {
                    self.sleepFadeTriggered = true
                    if self.isPlaying {
                        self.engine.beginSleepFadeOut(durationSeconds: max(0.5, remaining))
                    }
                }

                if remaining <= 0.05 {
                    self.completeSleepTimerStop()
                    break
                }
            }
        }
    }

    public func setSleepTimerEndOfSong() {
        sleepTimerTickTask?.cancel()
        sleepTimerTickTask = nil
        sleepTimerTargetDate = nil
        sleepTimerRemainingSeconds = nil
        isSleepTimerTimedActive = false
        sleepFadeTriggered = false
        sleepTimerEndOfSong = true
        sleepTimerMode = .endOfSong

        // Prevent gapless advance and apply a gentle fade-out at the end of the current track
        engine.setStopAtEndOfCurrentTrack(true, fadeOutSeconds: 2.5)
        refreshPreloadedNextTrack()
    }

    public func setSleepTimerEndOfAlbum() {
        sleepTimerTickTask?.cancel()
        sleepTimerTickTask = nil
        sleepTimerTargetDate = nil
        sleepTimerRemainingSeconds = nil
        isSleepTimerTimedActive = false
        sleepFadeTriggered = false
        sleepTimerEndOfSong = false
        sleepTimerMode = .endOfAlbum
        engine.cancelSleepFadeOut()
        refreshPreloadedNextTrack()
    }

    public func setSleepTimerEndOfQueue() {
        sleepTimerTickTask?.cancel()
        sleepTimerTickTask = nil
        sleepTimerTargetDate = nil
        sleepTimerRemainingSeconds = nil
        isSleepTimerTimedActive = false
        sleepFadeTriggered = false
        sleepTimerEndOfSong = false
        sleepTimerMode = .endOfQueue
        engine.cancelSleepFadeOut()
        refreshPreloadedNextTrack()
    }

    public func cancelSleepTimer() {
        sleepTimerTickTask?.cancel()
        sleepTimerTickTask = nil
        sleepTimerTargetDate = nil
        sleepTimerRemainingSeconds = nil
        isSleepTimerTimedActive = false
        sleepTimerEndOfSong = false
        sleepTimerMode = .off
        sleepFadeTriggered = false
        engine.cancelSleepFadeOut()
        refreshPreloadedNextTrack()
    }

    public func clearPlaybackError() {
        lastPlaybackError = nil
    }

    // MARK: - Background Loudness Levelling Scanner

    public func startBackgroundLoudnessScan() {
        guard let loudnessScanner else { return }
        if enableSystemIntegration {
            MobileLoudnessBackgroundScanner.scheduleBackgroundProcessingIfNeeded()
        }
        let onProgress: @Sendable (MobileLoudnessScanProgress) -> Void = { [weak self] progress in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.isScanningLoudness = progress.isRunning
                self.loudnessScannedCount = progress.completed
                self.loudnessTotalNeedingScan = progress.total
                if progress.isRunning && progress.total > 0 {
                    self.loudnessScanProgressText = "Analyzing loudness (\(progress.completed) of \(progress.total))"
                } else {
                    self.loudnessScanProgressText = nil
                }
            }
        }
        let onTrackScanned: @Sendable (UUID, ReplayGainResult) -> Void = { [weak self] trackID, result in
            Task { @MainActor [weak self] in
                self?.applyComputedLoudness(trackID: trackID, result: result)
            }
        }
        Task {
            await loudnessScanner.startScanningIfNeeded(
                onProgress: onProgress,
                onTrackScanned: onTrackScanned
            )
        }
    }

    public func stopBackgroundLoudnessScan() async {
        await loudnessScanner?.cancel()
        isScanningLoudness = false
        loudnessScanProgressText = nil
    }

    // MARK: - Memory Management

    /// Releases retained UI artwork images and switches audio engine into battery-saving
    /// background IO / poll cadence to keep screen-off RAM < 50 MB and minimize wakeups.
    public func handleEnterBackground() {
        currentArtworkImage = nil
        engine.setBackgroundPlaybackMode(true)
        Task { @MainActor in
            await persistActiveSavedQueueSnapshotIfNeeded()
        }
    }

    /// Restores low-latency foreground cadence and downscaled artwork thumbnail on return.
    public func handleEnterForeground() {
        engine.setBackgroundPlaybackMode(false)
        if let track = currentTrack, currentArtworkImage == nil {
            loadArtworkAndLyricsAsync(for: track)
        }
    }

    // MARK: - Testing Hook for Deterministic Play Threshold Verification

    /// Advances the real listened-seconds accumulator deterministically for unit tests.
    public func recordListeningElapsedForTesting(seconds: Double) async {
        guard currentTrack != nil, seconds > 0 else { return }
        playSessionAccumulatedSeconds += seconds
        await checkAndRecordPlayThresholdIfCrossed()
    }

    // MARK: - Private Playback & Gapless Coordination

    private func resolvePlayableTrack(_ original: Track, queueIndex: Int?) -> (track: Track, existsOnDisk: Bool) {
        if let resolved = MobileTrackPathResolver.resolveFileURL(for: original, musicDirectoryURL: musicDirectoryURL) {
            if resolved.didRelocate {
                var healed = original
                healed.filePath = resolved.url.path
                if let queueIndex, queue.indices.contains(queueIndex), queue[queueIndex].id == healed.id {
                    queue[queueIndex] = healed
                }
                if let database {
                    Task.detached(priority: .utility) {
                        try? await database.upsertTracks([healed])
                    }
                }
                return (healed, true)
            }
            return (original, true)
        }
        return (original, false)
    }

    private func sanitizedUserFacingPlaybackError(for error: Error, filePath: String) -> String {
        let raw = error.localizedDescription
        let nsError = error as NSError
        logger.error("Playback failed for \(filePath, privacy: .private): \(raw, privacy: .public)")

        let lower = raw.lowercased()
        let isMissingFile = lower.contains("file not found")
            || lower.contains("no such file")
            || lower.contains("couldn’t be opened because there is no such file")
            || lower.contains("couldn't be opened because there is no such file")
            || (nsError.domain == NSCocoaErrorDomain && nsError.code == NSFileReadNoSuchFileError)
            || (nsError.domain == NSPOSIXErrorDomain && nsError.code == Int(ENOENT))
        if isMissingFile {
            return "This song's file can't be found."
        }
        return UserFacingErrorFormatter.format(error, fallback: "This song couldn't be played.")
    }

    private func startPlayingCurrentQueueIndex(
        startAtSeconds: Double,
        startPaused: Bool,
        autoSkipMissingCount: Int = 0
    ) async {
        guard queue.indices.contains(currentQueueIndex) else { return }
        let resolution = resolvePlayableTrack(queue[currentQueueIndex], queueIndex: currentQueueIndex)
        let track = resolution.track

        // Explicitly refuse DSD & WMA via SupportedMobileFormats with clear one-line reason
        let decision = MobileAudioEngine.validateFormat(for: track)
        if case .refused(_, let reason) = decision {
            engine.stop()
            currentTrack = track
            isCurrentTrackLoved = track.isLoved
            currentTime = 0.0
            duration = track.effectiveDurationSeconds
            lastPlaybackError = reason
            isPlaying = false
            playbackStatus = .stopped
            MobileHaptics.error()
            updateSystemNowPlaying(includeArtwork: false, reloadWidget: true)
            return
        }

        currentTrack = track
        isCurrentTrackLoved = track.isLoved
        currentTime = max(0.0, startAtSeconds)
        duration = track.effectiveDurationSeconds
        lastPlaybackError = nil
        clearABLoop()
        restoreLyricsOffset(for: track)
        resetPlaySession(for: track)
        Task { @MainActor [weak self] in
            await self?.refreshBookmarksForCurrentTrack()
        }

        if !resolution.existsOnDisk {
            logger.error("Missing audio file at \(track.filePath, privacy: .private) (relative: \(track.relativePath ?? "", privacy: .private))")
            if autoSkipMissingCount > 0, currentQueueIndex + 1 < queue.count {
                currentQueueIndex += 1
                await startPlayingCurrentQueueIndex(
                    startAtSeconds: 0.0,
                    startPaused: startPaused,
                    autoSkipMissingCount: autoSkipMissingCount - 1
                )
                return
            }
            engine.stop()
            lastPlaybackError = "This song's file can't be found."
            isPlaying = false
            playbackStatus = .stopped
            MobileHaptics.error()
            updateSystemNowPlaying(includeArtwork: false, reloadWidget: true)
            return
        }

        // Update sequential-album context for ReplayGain Auto mode
        let rawNext = nextTrackCandidate()
        let nextIndex: Int? = {
            guard let rawNext else { return nil }
            if currentQueueIndex + 1 < queue.count, queue[currentQueueIndex + 1].id == rawNext.id {
                return currentQueueIndex + 1
            }
            if repeatMode == .all, queue.first?.id == rawNext.id {
                return 0
            }
            return nil
        }()
        let next: Track? = rawNext.map { resolvePlayableTrack($0, queueIndex: nextIndex).track }
        engine.isSequentialAlbumPlayback = isSequentialAlbumContext(current: track, next: next)

        loadArtworkAndLyricsAsync(for: track)

        do {
            try await engine.play(
                track: track,
                nextTrack: sleepTimerEndOfSong ? nil : next,
                startAtSeconds: startAtSeconds,
                startPaused: startPaused
            )
            applyFormatSnapshotToTelemetry(engine.currentFormatSnapshot, fallbackTrack: track)
            if engine.currentFormatSnapshot.sampleRateHz > 0 && duration <= 0 {
                duration = track.effectiveDurationSeconds
            }
            isPlaying = !startPaused
            playbackStatus = startPaused ? .paused : .playing
            playSessionLastTickWallTime = startPaused ? nil : Date()
            updateSystemNowPlaying(includeArtwork: false, reloadWidget: true)
            persistActiveSavedQueueSnapshotAsync()
        } catch {
            engine.stop()
            lastPlaybackError = sanitizedUserFacingPlaybackError(for: error, filePath: track.filePath)
            isPlaying = false
            playbackStatus = .stopped
            MobileHaptics.error()
            updateSystemNowPlaying(includeArtwork: false, reloadWidget: true)
        }
    }

    private func nextTrackCandidate() -> Track? {
        guard !queue.isEmpty else { return nil }
        if sleepTimerEndOfSong || sleepTimerMode == .endOfSong { return nil }
        if repeatMode == .one, queue.indices.contains(currentQueueIndex) {
            return queue[currentQueueIndex]
        }
        if currentQueueIndex + 1 < queue.count {
            let candidate = queue[currentQueueIndex + 1]
            if sleepTimerMode == .endOfAlbum, let cur = currentTrack {
                if AlbumGrouper.canonicalAlbumKey(for: cur) != AlbumGrouper.canonicalAlbumKey(for: candidate) {
                    return nil
                }
            }
            return candidate
        }
        if sleepTimerMode == .endOfAlbum || sleepTimerMode == .endOfQueue {
            return nil
        }
        if repeatMode == .all {
            return queue.first
        }
        return nil
    }

    private func refreshPreloadedNextTrack() {
        guard currentTrack != nil else { return }
        let next = nextTrackCandidate()
        let shouldStopAtEnd = (sleepTimerMode == .endOfSong)
            || ((sleepTimerMode == .endOfAlbum || sleepTimerMode == .endOfQueue) && next == nil)
        engine.setStopAtEndOfCurrentTrack(shouldStopAtEnd, fadeOutSeconds: 2.5)
        if let cur = currentTrack {
            engine.isSequentialAlbumPlayback = isSequentialAlbumContext(current: cur, next: next)
        }
        engine.preloadNextTrack(next)
    }

    private func isSequentialAlbumContext(current: Track, next: Track?) -> Bool {
        if let next,
           AlbumGrouper.canonicalAlbumKey(for: current) == AlbumGrouper.canonicalAlbumKey(for: next) {
            return true
        }
        if currentQueueIndex > 0, queue.indices.contains(currentQueueIndex - 1) {
            let prev = queue[currentQueueIndex - 1]
            if AlbumGrouper.canonicalAlbumKey(for: prev) == AlbumGrouper.canonicalAlbumKey(for: current) {
                return true
            }
        }
        return false
    }

    private func wireEngineCallbacks() {
        engine.onPlaybackStateChanged = { [weak self] newStatus in
            guard let self else { return }
            self.playbackStatus = newStatus
            self.isPlaying = (newStatus == .playing)
            if newStatus == .playing {
                self.playSessionLastTickWallTime = Date()
            } else {
                self.recordListeningWallClockTick()
            }
            self.updateSystemNowPlaying(includeArtwork: false, reloadWidget: true)
        }

        engine.onProgressUpdated = { [weak self] elapsed, total in
            guard let self else { return }
            self.currentTime = elapsed
            if total > 0 {
                self.duration = total
            }
            if let loopStart = self.abLoopStartSeconds,
               let loopEnd = self.abLoopEndSeconds,
               loopEnd > loopStart + 0.25,
               elapsed >= loopEnd,
               Date().timeIntervalSince(self.lastABLoopJumpWallTime) >= 0.35 {
                self.lastABLoopJumpWallTime = Date()
                self.seek(to: loopStart)
                return
            }
            self.recordListeningWallClockTick()
            if !self.playSessionHasRecordedPlay {
                Task { @MainActor in
                    await self.checkAndRecordPlayThresholdIfCrossed()
                }
            }
            if self.enableSystemIntegration,
               Date().timeIntervalSince(self.lastNowPlayingProgressPush) >= 1.0 {
                self.lastNowPlayingProgressPush = Date()
                self.nowPlayingController.updatePlaybackProgress(
                    elapsedSeconds: elapsed,
                    status: self.playbackStatus,
                    playbackRate: self.playbackRate
                )
            }
        }

        engine.onGaplessTrackAdvanced = { [weak self] newTrack, formatSnapshot in
            guard let self else { return }
            Task { @MainActor in
                await self.handleGaplessAdvance(to: newTrack, formatSnapshot: formatSnapshot)
            }
        }

        engine.onStreamCompleted = { [weak self] in
            guard let self else { return }
            Task { @MainActor in
                await self.handleStreamCompleted()
            }
        }

        engine.onSleepFadeFinished = { [weak self] in
            guard let self else { return }
            self.completeSleepTimerStop()
        }

        engine.onRouteChanged = { [weak self] kind, name in
            guard let self else { return }
            self.handleRouteChange(kind: kind, name: name)
        }

        engine.onHeadphonesUnplugged = { [weak self] in
            guard let self else { return }
            self.isPlaying = false
            self.playbackStatus = self.currentTrack == nil ? .stopped : .paused
            self.updateSystemNowPlaying(includeArtwork: false, reloadWidget: true)
        }

        engine.onError = { [weak self] message in
            guard let self else { return }
            self.logger.error("Audio engine reported error: \(message, privacy: .public)")
            let lower = message.lowercased()
            if lower.contains("file not found") || lower.contains("no such file") {
                self.lastPlaybackError = "This song's file can't be found."
            } else if message.contains("/Users/") || message.contains("/var/mobile/") || message.contains("CoreSimulator") {
                self.lastPlaybackError = "This song couldn't be played."
            } else {
                self.lastPlaybackError = message
            }
        }
    }

    private func handleGaplessAdvance(
        to newTrack: Track,
        formatSnapshot: MobileEngineFormatSnapshot
    ) async {
        await finalizePlaySessionDurationIfNeeded()

        if repeatMode != .one {
            if currentQueueIndex + 1 < queue.count && queue[currentQueueIndex + 1].id == newTrack.id {
                currentQueueIndex += 1
            } else if repeatMode == .all && queue.first?.id == newTrack.id {
                currentQueueIndex = 0
            } else if let idx = queue.firstIndex(where: { $0.id == newTrack.id }) {
                currentQueueIndex = idx
            }
        }

        currentTrack = newTrack
        isCurrentTrackLoved = newTrack.isLoved
        currentTime = 0.0
        duration = newTrack.effectiveDurationSeconds
        clearABLoop()
        restoreLyricsOffset(for: newTrack)
        applyFormatSnapshotToTelemetry(formatSnapshot, fallbackTrack: newTrack)
        resetPlaySession(for: newTrack)
        playSessionLastTickWallTime = Date()

        loadArtworkAndLyricsAsync(for: newTrack)
        Task { @MainActor [weak self] in
            await self?.refreshBookmarksForCurrentTrack()
        }
        refreshPreloadedNextTrack()
        updateSystemNowPlaying(includeArtwork: false, reloadWidget: true)
        persistActiveSavedQueueSnapshotAsync()
    }

    private func handleStreamCompleted() async {
        await finalizePlaySessionDurationIfNeeded()

        if sleepTimerEndOfSong || sleepTimerMode == .endOfSong {
            completeSleepTimerStop()
            return
        }
        if (sleepTimerMode == .endOfAlbum || sleepTimerMode == .endOfQueue) && nextTrackCandidate() == nil {
            completeSleepTimerStop()
            return
        }

        // If another track exists in queue (for example, if preloading failed or queue was modified late), advance cleanly
        if let next = nextTrackCandidate() {
            if repeatMode == .one {
                await startPlayingCurrentQueueIndex(startAtSeconds: 0.0, startPaused: false)
                return
            }
            if currentQueueIndex + 1 < queue.count {
                currentQueueIndex += 1
                await startPlayingCurrentQueueIndex(
                    startAtSeconds: 0.0,
                    startPaused: false,
                    autoSkipMissingCount: max(0, queue.count - currentQueueIndex - 1)
                )
                return
            } else if repeatMode == .all && next.id == queue.first?.id {
                currentQueueIndex = 0
                await startPlayingCurrentQueueIndex(
                    startAtSeconds: 0.0,
                    startPaused: false,
                    autoSkipMissingCount: max(0, queue.count - 1)
                )
                return
            }
        }

        engine.stop()
        isPlaying = false
        playbackStatus = .stopped
        currentTime = 0.0
        updateSystemNowPlaying(includeArtwork: false, reloadWidget: true)
    }

    private func completeSleepTimerStop() {
        sleepTimerTickTask?.cancel()
        sleepTimerTickTask = nil
        sleepTimerTargetDate = nil
        sleepTimerRemainingSeconds = nil
        isSleepTimerTimedActive = false
        sleepTimerEndOfSong = false
        sleepTimerMode = .off
        sleepFadeTriggered = false
        engine.cancelSleepFadeOut()
        engine.pause()
        isPlaying = false
        playbackStatus = currentTrack == nil ? .stopped : .paused
        updateSystemNowPlaying(includeArtwork: false, reloadWidget: true)
        Task { @MainActor in
            await persistActiveSavedQueueSnapshotIfNeeded()
        }
    }

    // MARK: - On-Device Play Count & Play History (30s or 50% Threshold)

    private func resetPlaySession(for track: Track?) {
        playSessionTrackID = track?.id
        playSessionAccumulatedSeconds = 0.0
        playSessionLastTickWallTime = nil
        playSessionHasRecordedPlay = false
        playSessionRecordedAt = nil
    }

    private func recordListeningWallClockTick() {
        guard isPlaying, playSessionTrackID != nil else {
            playSessionLastTickWallTime = nil
            return
        }
        let now = Date()
        if let last = playSessionLastTickWallTime {
            let delta = now.timeIntervalSince(last)
            if delta > 0 && delta < 10.0 {
                playSessionAccumulatedSeconds += delta
            }
        }
        playSessionLastTickWallTime = now
    }

    private func playThresholdSeconds(for track: Track) -> Double {
        let dur = duration > 0 ? duration : track.effectiveDurationSeconds
        guard dur > 0 else { return 30.0 }
        return min(30.0, max(1.0, dur * 0.5))
    }

    private func checkAndRecordPlayThresholdIfCrossed() async {
        guard !playSessionHasRecordedPlay,
              let track = currentTrack,
              playSessionTrackID == track.id else {
            return
        }
        let threshold = playThresholdSeconds(for: track)
        guard playSessionAccumulatedSeconds >= threshold else { return }

        playSessionHasRecordedPlay = true
        let playedAt = Date()
        playSessionRecordedAt = playedAt
        let listened = playSessionAccumulatedSeconds

        if var updated = currentTrack, updated.id == track.id {
            updated.playCount += 1
            updated.lastPlayed = playedAt
            currentTrack = updated
        }
        if queue.indices.contains(currentQueueIndex) && queue[currentQueueIndex].id == track.id {
            queue[currentQueueIndex].playCount += 1
            queue[currentQueueIndex].lastPlayed = playedAt
        }

        if let database {
            try? await database.recordPlay(
                trackID: track.id,
                completed: true,
                durationPlayed: listened,
                playedAt: playedAt
            )
            // Surgical O(1) delta notification instead of triggering a full 50k SQLite reload every 30s!
            NotificationCenter.default.post(
                name: .sonoKeepMobileTrackMetadataDidChange,
                object: self,
                userInfo: [
                    MobileTrackDeltaUserInfoKey.trackID: track.id,
                    MobileTrackDeltaUserInfoKey.playCount: (currentTrack?.id == track.id ? currentTrack?.playCount : nil) ?? (track.playCount + 1),
                    MobileTrackDeltaUserInfoKey.lastPlayed: playedAt
                ]
            )
        }
    }

    private func finalizePlaySessionDurationIfNeeded() async {
        recordListeningWallClockTick()
        await checkAndRecordPlayThresholdIfCrossed()
        if playSessionHasRecordedPlay,
           let trackID = playSessionTrackID,
           let playedAt = playSessionRecordedAt,
           let database {
            try? await database.updateLatestPlayDuration(
                trackID: trackID,
                playedAt: playedAt,
                durationPlayed: playSessionAccumulatedSeconds
            )
        }
    }

    // MARK: - DSP & Telemetry Synchronization

    private func applyActiveRouteEQToEngine() {
        let effective = isEQBypassedForCompare
            ? EQSettings.flat
            : perRouteEQ.settings(for: telemetry.outputRouteKind, deviceName: telemetry.outputRouteName)
        engine.applyEQSettings(effective)
        syncEngineDSPStagesToTelemetry()
    }

    private func syncEngineDSPStagesToTelemetry() {
        telemetry.outputSampleRateHz = engine.configuredSampleRateHz
        telemetry.audioSessionSampleRateHz = engine.audioSessionReportedSampleRateHz
        telemetry.activeDSPStages = engine.activeDSPStageLabels()
        telemetry.isUSBDACSampleRateMatching = matchUSBDACSampleRate
    }

    private func syncReplayGainSettingsToEngine() {
        engine.replayGainSettings = ReplayGainSettings(
            mode: loudnessLevellingEnabled ? .auto : .off,
            preampDb: 0.0,
            nonReplayGainPreampDb: -4.0,
            preventClipping: true
        )
        telemetry.replayGainDB = engine.currentFormatSnapshot.replayGainDB
        syncEngineDSPStagesToTelemetry()
    }

    private func applyFormatSnapshotToTelemetry(
        _ snapshot: MobileEngineFormatSnapshot,
        fallbackTrack: Track
    ) {
        telemetry.codecName = snapshot.codecName.isEmpty ? fallbackTrack.format.displayName : snapshot.codecName
        telemetry.bitDepth = snapshot.bitDepth > 0 ? snapshot.bitDepth : fallbackTrack.bitDepth
        telemetry.sampleRateHz = snapshot.sampleRateHz > 0 ? snapshot.sampleRateHz : fallbackTrack.sampleRate
        telemetry.channels = max(1, snapshot.channels)
        telemetry.outputRouteKind = engine.currentRouteKind
        telemetry.outputRouteName = engine.currentRouteName
        telemetry.outputSampleRateHz = snapshot.outputSampleRateHz
        telemetry.audioSessionSampleRateHz = snapshot.audioSessionSampleRateHz
        telemetry.replayGainDB = snapshot.replayGainDB
        telemetry.isLosslessSource = fallbackTrack.isLossless
        telemetry.isDSDSource = snapshot.isDSDSource || fallbackTrack.format == .dsf || fallbackTrack.format == .dff
        telemetry.dsdRateLabel = snapshot.dsdRateLabel
        telemetry.activeDSPStages = snapshot.activeDSPStages
        telemetry.isUSBDACSampleRateMatching = matchUSBDACSampleRate
    }

    private func applyComputedLoudness(trackID: UUID, result: ReplayGainResult) {
        if var track = currentTrack, track.id == trackID {
            track.replayGainTrackDb = result.trackGainDb
            track.replayGainTrackPeak = result.trackPeak
            currentTrack = track
            syncReplayGainSettingsToEngine()
        }
        for i in queue.indices where queue[i].id == trackID {
            queue[i].replayGainTrackDb = result.trackGainDb
            queue[i].replayGainTrackPeak = result.trackPeak
        }
    }

    // MARK: - Artwork Downscaling, Subtle Color Tint & Local Lyrics

    private func loadArtworkAndLyricsAsync(for track: Track) {
        artworkSeed = nil
        engine.telemetryTap.requestFlush()
        assetLoadTask?.cancel()
        let trackID = track.id
        let fileURL = URL(fileURLWithPath: track.filePath)
        let artworkHash = track.artworkHash
        let db = self.database

        assetLoadTask = Task { [weak self] in
            // 1. Load local embedded + sidecar .lrc/.txt lyrics off main thread (ZERO network access)
            let lyricsTask = Task.detached(priority: .utility) { () -> (LyricsData, [SyncedLyricLine]) in
                let loaded = LyricsManager.loadLyrics(for: fileURL, track: track)
                let parsed: [SyncedLyricLine]
                if let lrc = loaded.syncedLRC, !lrc.isEmpty {
                    parsed = LyricsManager.parseLRC(lrc).lines
                } else {
                    parsed = []
                }
                return (loaded, parsed)
            }

            // 2. Load artwork through the unified MobileArtworkCache (.img + thumb_<hash>_<px>.jpg)
            // instead of bypassing disk cache with mismatched `.jpg` filenames.
            let artworkCache = MobileArtworkCache.shared
            if let db { artworkCache.configure(database: db) }
            let rawArtData = await artworkCache.loadOriginalData(
                artworkHash: artworkHash,
                trackFilePath: fileURL.path
            )

            var extracted: ArtworkColorSeed?
            if let data = rawArtData, !Task.isCancelled {
                extracted = await ArtworkPaletteExtractor.shared.extractPalette(
                    artworkHash: artworkHash ?? trackID.uuidString,
                    imageData: data,
                    trackTitleHint: track.displayTitle
                )
            }
            let seed = extracted

            async let heroImageTask = artworkCache.loadImage(
                artworkHash: artworkHash,
                trackFilePath: fileURL.path,
                maxPixelSize: 600
            )
            async let widgetPathTask = artworkCache.ensureWidgetThumbnailPath(
                artworkHash: artworkHash,
                trackFilePath: fileURL.path,
                maxPixelSize: 300
            )
            async let tintTask = artworkCache.dominantTint(
                artworkHash: artworkHash,
                trackFilePath: fileURL.path
            )

            let uiImage = await heroImageTask
            let widgetFilePath = await widgetPathTask
            let dominantUIColor = await tintTask
            let tintColor: Color? = dominantUIColor.map { Color(uiColor: $0) }
                ?? uiImage.flatMap { Self.extractSubtleTintColor(from: $0) }

            let lockScreenData: Data? = await Task.detached(priority: .utility) {
                uiImage?.jpegData(compressionQuality: 0.82)
            }.value

            let processedArt = (
                image: uiImage,
                downscaledData: lockScreenData,
                widgetPath: widgetFilePath,
                tint: tintColor
            )

            let (lyricsData, syncedLines) = await lyricsTask.value

            guard !Task.isCancelled else { return }
            await MainActor.run { [weak self] in
                guard let self, self.currentTrack?.id == trackID else { return }
                self.currentLyrics = lyricsData
                self.parsedSyncedLyrics = syncedLines
                self.artworkSeed = seed
                self.currentArtworkImage = processedArt.image
                self.currentArtworkTintColor = processedArt.tint
                self.currentWidgetArtworkPath = processedArt.widgetPath
                self.updateSystemNowPlaying(
                    includeArtwork: true,
                    artworkData: processedArt.downscaledData,
                    reloadWidget: true
                )
            }
        }
    }

    private nonisolated static func downscaleImage(data: Data, maxPixelSize: Int) -> UIImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else {
            return UIImage(data: data)
        }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize
        ]
        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            return UIImage(data: data)
        }
        return UIImage(cgImage: cgImage)
    }

    private nonisolated static func extractSubtleTintColor(from image: UIImage) -> Color? {
        guard let cgImage = image.cgImage else { return nil }
        let dim = 16
        var pixels = [UInt8](repeating: 0, count: dim * dim * 4)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: &pixels,
            width: dim,
            height: dim,
            bitsPerComponent: 8,
            bytesPerRow: dim * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        ctx.interpolationQuality = .low
        ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: dim, height: dim))

        var rSum: Double = 0
        var gSum: Double = 0
        var bSum: Double = 0
        var weightSum: Double = 0

        for idx in stride(from: 0, to: pixels.count, by: 4) {
            let r = Double(pixels[idx]) / 255.0
            let g = Double(pixels[idx + 1]) / 255.0
            let b = Double(pixels[idx + 2]) / 255.0
            let maxC = max(r, max(g, b))
            let minC = min(r, min(g, b))
            let sat = maxC > 0 ? (maxC - minC) / maxC : 0
            // Favor moderately saturated, non-extreme pixels for a refined album tint
            let w = 0.25 + sat * 1.5
            rSum += r * w
            gSum += g * w
            bSum += b * w
            weightSum += w
        }

        guard weightSum > 0 else { return nil }
        return Color(
            red: min(1.0, max(0.0, rSum / weightSum)),
            green: min(1.0, max(0.0, gSum / weightSum)),
            blue: min(1.0, max(0.0, bSum / weightSum))
        )
    }

    // MARK: - Lock Screen, Control Center, Remote Commands & Widget Snapshot

    private func wireRemoteCommands() {
        nowPlayingController.onPlay = { [weak self] in
            self?.resumePlayback()
        }
        nowPlayingController.onPause = { [weak self] in
            self?.pausePlayback()
        }
        nowPlayingController.onTogglePlayPause = { [weak self] in
            self?.togglePlayPause()
        }
        nowPlayingController.onStop = { [weak self] in
            self?.stopPlayback()
        }
        nowPlayingController.onNextTrack = { [weak self] in
            Task { @MainActor in await self?.nextTrack() }
        }
        nowPlayingController.onPreviousTrack = { [weak self] in
            Task { @MainActor in await self?.previousTrack() }
        }
        nowPlayingController.onSeek = { [weak self] seconds in
            self?.seek(to: seconds)
        }
        nowPlayingController.onLikeChanged = { [weak self] loved in
            Task { @MainActor in
                guard let self, self.isCurrentTrackLoved != loved else { return }
                await self.toggleLoveCurrentTrack()
            }
        }
        nowPlayingController.onRatingChanged = { [weak self] rating in
            Task { @MainActor in
                await self?.setRatingForCurrentTrack(rating)
            }
        }
        nowPlayingController.onSkipForward = { [weak self] interval in
            self?.skipForward(seconds: interval)
        }
        nowPlayingController.onSkipBackward = { [weak self] interval in
            self?.skipBackward(seconds: interval)
        }
        nowPlayingController.onChangePlaybackRate = { [weak self] rate in
            self?.playbackRate = Double(rate)
        }
        nowPlayingController.onChangeShuffleMode = { [weak self] enabled in
            guard let self, self.isShuffleEnabled != enabled else { return }
            self.toggleShuffle()
        }
        nowPlayingController.onChangeRepeatMode = { [weak self] mode in
            guard let self else { return }
            self.repeatMode = mode
            self.refreshPreloadedNextTrack()
        }
        nowPlayingController.onBookmark = { [weak self] in
            Task { @MainActor in
                await self?.addBookmark()
            }
        }
        nowPlayingController.activate()
    }

    private func updateSystemNowPlaying(
        includeArtwork: Bool,
        artworkData: Data? = nil,
        reloadWidget: Bool
    ) {
        if enableSystemIntegration {
            nowPlayingController.updateNowPlaying(
                track: currentTrack,
                status: playbackStatus,
                elapsedSeconds: currentTime,
                durationSeconds: duration,
                artworkData: includeArtwork ? artworkData : nil,
                playbackRate: playbackRate,
                isShuffleEnabled: isShuffleEnabled,
                repeatMode: repeatMode
            )
        }

        let groupDefaults = UserDefaults(suiteName: MobileAppGroup.identifier)
        let accentRaw = groupDefaults?.string(forKey: DefaultsKey.activeAccentRawValue)
            ?? userDefaults.string(forKey: DefaultsKey.activeAccentRawValue)
            ?? SKAccentColor.system.rawValue
        let widgetSkinRaw = groupDefaults?.string(forKey: WidgetNowPlayingSnapshot.widgetSkinDefaultsKey)
            ?? userDefaults.string(forKey: WidgetNowPlayingSnapshot.widgetSkinDefaultsKey)
            ?? StudioWidgetSkinStyle.standard.rawValue
        let activeQueueName = activeSavedQueueID.flatMap { id in
            savedQueues.first(where: { $0.id == id })?.name
        } ?? savedQueues.first?.name
        let snapshot: WidgetNowPlayingSnapshot
        if let track = currentTrack {
            snapshot = WidgetNowPlayingSnapshot(
                trackID: track.id,
                title: track.displayTitle,
                artist: track.artistDisplay.isEmpty ? "Unknown Artist" : track.artistDisplay,
                album: track.album,
                isPlaying: isPlaying,
                isLoved: isCurrentTrackLoved,
                formatSummary: telemetry.formattedBadge,
                artworkFilePath: hideTrackTitleOnLockScreen ? nil : currentWidgetArtworkPath,
                accentRawValue: accentRaw,
                widgetSkinRawValue: widgetSkinRaw,
                elapsedSeconds: currentTime,
                durationSeconds: duration,
                playbackRate: playbackRate,
                activeSavedQueueName: activeQueueName,
                hideTrackTitleOnLockScreen: hideTrackTitleOnLockScreen,
                updatedAt: Date()
            )
        } else {
            snapshot = WidgetNowPlayingSnapshot(
                trackID: nil,
                title: "Not Playing",
                artist: "SonoKeep",
                album: "",
                isPlaying: false,
                isLoved: false,
                formatSummary: "",
                artworkFilePath: nil,
                accentRawValue: accentRaw,
                widgetSkinRawValue: widgetSkinRaw,
                elapsedSeconds: 0,
                durationSeconds: 0,
                playbackRate: 1.0,
                activeSavedQueueName: activeQueueName,
                hideTrackTitleOnLockScreen: hideTrackTitleOnLockScreen,
                updatedAt: Date()
            )
        }
        snapshot.save()

        if enableSystemIntegration {
            MobileLiveActivityCoordinator.shared.sync(
                track: currentTrack,
                isPlaying: isPlaying,
                elapsedSeconds: currentTime,
                durationSeconds: duration,
                formatBadge: telemetry.formattedBadge,
                accentRawValue: accentRaw,
                artworkFilePath: currentWidgetArtworkPath,
                playbackRate: playbackRate,
                isLoved: isCurrentTrackLoved,
                hideTrackTitleOnLockScreen: hideTrackTitleOnLockScreen
            )
        }

        if enableSystemIntegration && reloadWidget {
            let now = Date()
            if now.timeIntervalSince(lastWidgetReloadDate) >= 0.4 {
                lastWidgetReloadDate = now
                WidgetCenter.shared.reloadAllTimelines()
                if #available(iOS 18.0, *) {
                    ControlCenter.shared.reloadAllControls()
                }
            }
        }

        NotificationCenter.default.post(name: .sonoKeepMobilePlaybackStateDidChange, object: self)
    }

    // MARK: - Lifecycle & Persistence Helpers

    private func installLifecycleObservers() {
        let nc = NotificationCenter.default

        let bg = nc.addObserver(
            forName: UIApplication.didEnterBackgroundNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.handleEnterBackground()
            }
        }
        let fg = nc.addObserver(
            forName: UIApplication.willEnterForegroundNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.handleEnterForeground()
            }
        }
        let mem = nc.addObserver(
            forName: UIApplication.didReceiveMemoryWarningNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.currentArtworkImage = nil
            }
        }
        let cmd = nc.addObserver(
            forName: .sonoKeepMobilePlaybackCommand,
            object: nil,
            queue: .main
        ) { [weak self] note in
            // Prevent C1 double-toggle when MobileIntentRouter already executed the command directly.
            if note.object is MobileIntentRouter || (note.userInfo?["alreadyExecuted"] as? Bool == true) {
                return
            }
            let action = (note.userInfo?["action"] as? String ?? note.object as? String)?.lowercased()
            Task { @MainActor [weak self] in
                guard let self, let action else { return }
                switch action {
                case "toggle", "toggleplaypause":
                    self.togglePlayPause()
                case "play":
                    if !self.isPlaying { self.togglePlayPause() }
                case "pause":
                    if self.isPlaying { self.pausePlayback() }
                case "next":
                    await self.nextTrack()
                case "previous", "prev":
                    await self.previousTrack()
                default:
                    break
                }
            }
        }

        lifecycleObservers = [bg, fg, mem, cmd]
    }

    private func persistPerRouteEQ() {
        persistCodable(perRouteEQ, forKey: DefaultsKey.perRouteEQ)
    }

    private func persistCodable<T: Encodable>(_ value: T, forKey key: String) {
        guard let data = try? JSONEncoder().encode(value) else { return }
        userDefaults.set(data, forKey: key)
    }

    private static func loadCodable<T: Decodable>(_ type: T.Type, from defaults: UserDefaults, key: String) -> T? {
        guard let data = defaults.data(forKey: key) else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }

    private func restoreLyricsOffset(for track: Track) {
        lyricsOffsetSeconds = persistedLyricsOffsets[track.id.uuidString] ?? 0.0
    }

    private func persistCurrentTrackLyricsOffset() {
        guard let trackID = currentTrack?.id.uuidString else { return }
        if abs(lyricsOffsetSeconds) < 0.01 {
            persistedLyricsOffsets.removeValue(forKey: trackID)
        } else {
            persistedLyricsOffsets[trackID] = lyricsOffsetSeconds
            if persistedLyricsOffsets.count > 250 {
                let overflow = persistedLyricsOffsets.count - 250
                for key in persistedLyricsOffsets.keys.prefix(overflow) where key != trackID {
                    persistedLyricsOffsets.removeValue(forKey: key)
                }
            }
        }
        persistCodable(persistedLyricsOffsets, forKey: DefaultsKey.lyricsOffsets)
    }

    private func persistActiveSavedQueueSnapshotAsync() {
        persistSavedQueueTask?.cancel()
        persistSavedQueueTask = Task { @MainActor [weak self] in
            await self?.persistActiveSavedQueueSnapshotIfNeeded()
        }
    }

    private func persistActiveSavedQueueSnapshotIfNeeded() async {
        guard !Task.isCancelled,
              let activeID = activeSavedQueueID,
              !queue.isEmpty,
              var saved = savedQueues.first(where: { $0.id == activeID }) else {
            return
        }
        saved.trackIDs = queue.map(\.id)
        saved.currentIndex = max(0, min(max(0, queue.count - 1), currentQueueIndex))
        saved.currentPositionSeconds = max(0.0, currentTime)
        saved.updatedAt = Date()
        saveSessionState(
            SavedQueueSessionState(
                isShuffleEnabled: isShuffleEnabled,
                repeatMode: repeatMode,
                originalPositions: originalPositions
            ),
            forSavedQueueID: activeID
        )
        if let database {
            do {
                let updated = try await database.updateSavedQueuePlayback(saved)
                guard !Task.isCancelled else { return }
                if !updated && activeSavedQueueID == activeID { activeSavedQueueID = nil }
                await refreshSavedQueues()
            } catch {
                if !Task.isCancelled { queueError = "Couldn’t save your place in this queue." }
            }
        } else if let idx = savedQueues.firstIndex(where: { $0.id == activeID }) {
            inMemorySavedTracks[activeID] = queue
            savedQueues[idx] = saved
        }
    }
}

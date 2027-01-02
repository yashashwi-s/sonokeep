import Security
import AVFoundation
import SonoKeepIntegrations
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

public struct MobileImplicitSessionSnapshot: Codable, Sendable, Equatable {
    public let queueTrackIDs: [UUID]
    public let currentQueueIndex: Int
    public let elapsedSeconds: Double
    public let isShuffleEnabled: Bool
    public let repeatMode: RepeatMode
    public let activeSavedQueueID: UUID?
    public let queueSourceLabel: String?
    public let updatedAt: Date
    public var originalPositions: [Int]? = nil
    public var shuffleMode: ShuffleMode? = nil
    /// The songs of the queue that come from a music server. The library does not know them.
    public var serverSongs: [MobileSavedServerSong]? = nil
}

/// Shared App Group sleep timer payload read by Live Activity / Dynamic Island extensions.
public struct MobileSleepTimerLiveSnapshot: Codable, Sendable, Equatable {
    public static let defaultsKey = "audio.sonokeep.mobile.sleepTimerLiveSnapshot.v1"

    public let modeRawValue: String
    public let targetDate: Date?
    public let remainingSongs: Int?
    public let updatedAt: Date

    public init(modeRawValue: String, targetDate: Date? = nil, remainingSongs: Int? = nil, updatedAt: Date = Date()) {
        self.modeRawValue = modeRawValue
        self.targetDate = targetDate
        self.remainingSongs = remainingSongs
        self.updatedAt = updatedAt
    }

    public var badgeKey: String {
        let targetStamp = targetDate.map { String(Int(clamped: $0.timeIntervalSince1970.rounded())) } ?? "none"
        let songsStamp = remainingSongs.map(String.init) ?? "none"
        return "\(modeRawValue)|\(targetStamp)|\(songsStamp)"
    }
}

/// Lightweight persisted target entry written to the shared App Group container so iOS 18
/// Control Center widgets can list Playlists and Saved Queues without opening SQLite.
public struct MobileControlTargetEntry: Codable, Sendable, Equatable, Identifiable {
    public let id: String
    public let kind: String
    public let title: String
    public let subtitle: String

    public init(id: String, kind: String, title: String, subtitle: String) {
        self.id = id
        self.kind = kind
        self.title = title
        self.subtitle = subtitle
    }
}

/// Lightweight snapshot of the user's playback context captured before entering private
/// Edition Compare or Blind ABX audition so teardown restores the exact prior track,
/// position, and queue cleanly without losing state.
public struct MobilePlaybackAuditionSnapshot: Equatable, Sendable {
    public internal(set) var track: Track?
    public let positionSeconds: Double
    public let wasPlaying: Bool
    public internal(set) var queue: [Track]
    public let currentQueueIndex: Int
    public let queueSourceLabel: String?
    public let activeSavedQueueID: UUID?
    public let isShuffleEnabled: Bool
    public let originalPositions: [Int]?
    public let repeatMode: RepeatMode
}

extension MobileTrackDeltaUserInfoKey {
    static let resumePosition = "resumePositionSeconds"
}

fileprivate enum MobilePlaybackPersistenceQueue {
    static let queue = DispatchQueue(label: "audio.sonokeep.mobile.playback.persistence", qos: .utility)
}

// The app and WidgetKit compile separate snapshot models. Flatten the queue identifier
// into the app's existing JSON so either target can rewrite it without losing the ID.
extension WidgetNowPlayingSnapshot {
    private struct QueueIdentity: Codable {
        var activeSavedQueueID: UUID?
    }

    private struct NamedSnapshot: Encodable {
        let snapshot: WidgetNowPlayingSnapshot
        let identity: QueueIdentity

        func encode(to encoder: Encoder) throws {
            try snapshot.encode(to: encoder)
            try identity.encode(to: encoder)
        }
    }

    func encodedSnapshot(activeSavedQueueID: UUID?) throws -> Data {
        let value = NamedSnapshot(snapshot: self, identity: QueueIdentity(activeSavedQueueID: activeSavedQueueID))
        return try JSONEncoder().encode(value)
    }

    func save(activeSavedQueueID: UUID?, completion: (@Sendable () -> Void)? = nil) {
        let snapshot = self
        let url = MobileAppGroup.widgetSnapshotURL
        MobilePlaybackPersistenceQueue.queue.async {
            if let data = try? snapshot.encodedSnapshot(activeSavedQueueID: activeSavedQueueID) {
                try? data.write(to: url, options: .atomic)
            }
            completion?()
        }
    }

    func savePreservingQueueIdentity() {
        let snapshot = self
        let url = MobileAppGroup.widgetSnapshotURL
        MobilePlaybackPersistenceQueue.queue.async {
            let data = try? Data(contentsOf: url)
            let identity = data.flatMap { try? JSONDecoder().decode(QueueIdentity.self, from: $0) }
            guard let encoded = try? snapshot.encodedSnapshot(activeSavedQueueID: identity?.activeSavedQueueID) else { return }
            try? encoded.write(to: url, options: .atomic)
        }
    }

    /// For the moment the app is swiped away: afterwards nothing could tell the widgets that the music stopped.
    static func saveStoppedBeforeTermination() {
        updatePreservingQueueIdentity { snapshot in
            snapshot.isPlaying = false
            snapshot.updatedAt = Date()
        }
        // One second at most: iOS ends the app right after, and the main thread must never hang here.
        let done = DispatchSemaphore(value: 0)
        MobilePlaybackPersistenceQueue.queue.async {
            WidgetCenter.shared.reloadAllTimelines()
            if #available(iOS 18.0, *) {
                ControlCenter.shared.reloadAllControls()
            }
            done.signal()
        }
        _ = done.wait(timeout: .now() + 1)
    }

    static func updatePreservingQueueIdentity(_ mutate: @escaping @Sendable (inout WidgetNowPlayingSnapshot) -> Void) {
        let url = MobileAppGroup.widgetSnapshotURL
        MobilePlaybackPersistenceQueue.queue.async {
            let data = try? Data(contentsOf: url)
            var snapshot = data.flatMap { try? JSONDecoder().decode(WidgetNowPlayingSnapshot.self, from: $0) }
                ?? WidgetNowPlayingSnapshot()
            let identity = data.flatMap { try? JSONDecoder().decode(QueueIdentity.self, from: $0) }
            mutate(&snapshot)
            guard let encoded = try? snapshot.encodedSnapshot(activeSavedQueueID: identity?.activeSavedQueueID) else { return }
            try? encoded.write(to: url, options: .atomic)
        }
    }
}

/// Dedicated meters & hearing-dose observable state so high-frequency exposure and clipping
/// updates only re-render Night Contour, EQ Clip Guard, and Hearing Safety views rather than
/// invalidating the root scene.
@MainActor
public final class MobilePlaybackMetersState: ObservableObject {
    @Published public var todayHearingDose: HearingDoseDailyRecord?
    @Published public var clippingMetrics: ClippingMetrics

    public init(
        todayHearingDose: HearingDoseDailyRecord? = nil,
        clippingMetrics: ClippingMetrics = .zero
    ) {
        self.todayHearingDose = todayHearingDose
        self.clippingMetrics = clippingMetrics
    }
}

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

/// Only waveform consumers observe this object. Neither cache hits nor completed
/// decodes publish a playback-controller change.
@MainActor
public final class MobileWaveformState: ObservableObject {
    @Published public private(set) var envelope: WaveformEnvelope?
    @Published public private(set) var trackID: UUID?
    internal private(set) var loadedTrackID: UUID?
    private let cache = SpectralWaveformCache(maxBytes: 32 * 1024 * 1024)
    private var revision: UInt64 = 0
    private var analysis: Task<Void, Never>?

    fileprivate func load(
        _ track: Track?,
        accessResolver: (@Sendable (String) -> (() -> Void)?)? = nil
    ) {
        revision &+= 1
        let request = revision
        let previous = analysis
        previous?.cancel()
        envelope = nil
        trackID = track?.id
        loadedTrackID = nil
        guard let track, !track.filePath.isEmpty else { return }
        loadedTrackID = track.id
        analysis = Task(priority: .utility) { [weak self, cache] in
            // Drain the previous decoder even during rapid gapless skips.
            await previous?.value
            guard !Task.isCancelled else { return }
            let lease = accessResolver?(track.filePath)
            defer { lease?() }
            let result = try? await WaveformAnalyzer().analyzeSpectral(
                for: track, cache: cache, bins: SpectralWaveformLayout.canonicalAnalysisBuckets
            )
            guard !Task.isCancelled, let self, self.revision == request, self.trackID == track.id else { return }
            self.envelope = result
            self.analysis = nil
        }
    }

    fileprivate func cancel() {
        revision &+= 1
        analysis?.cancel()
        analysis = nil
        if envelope == nil {
            loadedTrackID = nil
        }
    }

    fileprivate func clear(for nextTrackID: UUID?) {
        revision &+= 1
        analysis?.cancel()
        analysis = nil
        envelope = nil
        trackID = nextTrackID
        loadedTrackID = nil
    }

    deinit { analysis?.cancel() }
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
        static let implicitSession = "audio.sonokeep.mobile.implicitSession.v1"
        static let notedPosition = "audio.sonokeep.mobile.notedPosition.v1"
        static let perRouteEQ = "audio.sonokeep.mobile.perRouteEQ.v1"
        static let crossfadeEnabled = "audio.sonokeep.mobile.crossfadeEnabled.v1"
        static let crossfadeDuration = "audio.sonokeep.mobile.crossfadeDuration.v1"
        static let loudnessLevelling = "audio.sonokeep.mobile.loudnessLevelling.v1"
        static let activeAccentRawValue = "audio.sonokeep.mobile.activeAccentRawValue.v1"
        static let stereoMatrix = "audio.sonokeep.mobile.stereoMatrix.v1"
        static let convolution = "audio.sonokeep.mobile.convolution.v1"
        static let transitionIntelligence = "audio.sonokeep.mobile.transitionIntelligence.v1"
        static let settingsBeforeAlbumSession = "audio.sonokeep.mobile.settingsBeforeAlbumSession.v1"
        static let matchUSBDACSampleRate = "audio.sonokeep.mobile.matchUSBDACSampleRate.v1"
        static let playbackRate = "audio.sonokeep.mobile.playbackRate.v1"
        static let preservePitch = "audio.sonokeep.mobile.preservePitch.v1"
        static let gesturePreferences = "audio.sonokeep.mobile.gesturePreferences.v1"
        static let lyricsOffsets = "audio.sonokeep.mobile.lyricsOffsets.v1"
        static let savedQueueSessionStates = "audio.sonokeep.mobile.savedQueueSessionStates.v1"
        static let savedQueueShuffleModes = "audio.sonokeep.mobile.savedQueueShuffleModes.v1"
        static let replayGainSettings = "audio.sonokeep.mobile.replayGainSettings.v1"
        static let useSkipIntervalOnLockScreen = "audio.sonokeep.mobile.useSkipIntervalOnLockScreen.v1"
        static let lockScreenSkipIntervalSeconds = "audio.sonokeep.mobile.lockScreenSkipIntervalSeconds.v1"
        static let nightContourSettings = "audio.sonokeep.mobile.nightContourSettings.v1"
        static let fineDigitalTrimByRoute = "audio.sonokeep.mobile.fineDigitalTrimByRoute.v1"
        static let legacyWaveNNightContour = "audio.sonokeep.mobile.waveN.nightContour.v1"
        static let legacyWaveNFineTrimPrefix = "audio.sonokeep.mobile.waveN.fineTrimDb."
        static let didMigrateLegacyWaveNContourDefaults = "audio.sonokeep.mobile.waveN.migratedLegacyDefaults.v2"
        static let earMatchPins = "audio.sonokeep.mobile.waveN.earMatchPins.v1"
        static let pauseFadeMilliseconds = "audio.sonokeep.mobile.pauseFadeMilliseconds.v1"
        static let customEQPresets = "audio.sonokeep.mobile.customEQPresets.v1"
        static let toneConsoleSettings = "audio.sonokeep.mobile.toneConsoleSettings.v1"
        static let sleepTimerFadeOutSeconds = "audio.sonokeep.mobile.sleepTimerFadeOutSeconds.v1"
        static let artworkSwipeNavigatesAlbums = "audio.sonokeep.mobile.artworkSwipeNavigatesAlbums.v1"
        static let pauseOnVolumeZero = "audio.sonokeep.mobile.pauseOnVolumeZero.v1"
        static let previousTrackRestartThreshold = "audio.sonokeep.mobile.previousTrackRestartThreshold.v1"
        static let bluetoothAutoResumeDevices = "audio.sonokeep.mobile.bluetoothAutoResumeDevices.v1"
        static let eqBypassedGroupKey = "audio.sonokeep.mobile.eqBypassed.v1"
    }

    // MARK: - MobilePlaybackControlling Published Properties

    public let clock = MobilePlaybackClock()

    public let metersState = MobilePlaybackMetersState()

    public let waveform = MobileWaveformState()
    @Published public private(set) var currentTrack: Track? {
        didSet {
            if oldValue?.id != currentTrack?.id || oldValue?.filePath != currentTrack?.filePath
                || oldValue?.cueStartSeconds != currentTrack?.cueStartSeconds
                || oldValue?.cueEndSeconds != currentTrack?.cueEndSeconds
                || oldValue?.dateModified != currentTrack?.dateModified || oldValue?.fileSize != currentTrack?.fileSize {
                if isAppInBackground {
                    waveform.clear(for: currentTrack?.id)
                } else {
                    waveform.load(currentTrack, accessResolver: engine.securityScopedAccessResolver)
                }
            }
        }
    }
    @Published public private(set) var isPlaying: Bool = false {
        didSet { if oldValue, !isPlaying, isAppInBackground { saveBeforeSleep() } }
    }
    @Published public private(set) var isMiniPlayerDismissed: Bool = false
    @Published public private(set) var activeEarMatchPreviewToken: UUID? = nil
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
    @Published public private(set) var queueSourceLabel: String? = nil
    /// Not `@Published`, because that copies the whole queue when one of its songs changes: at 50,000 songs about 65 MB
    /// for a heart, a rating or a counted play. `_modify` changes the song where it is.
    public private(set) var queue: [Track] {
        get { queuedSongs }
        set {
            objectWillChange.send()
            queueRevision &+= 1
            queuedSongs = newValue
        }
        _modify {
            objectWillChange.send()
            queueRevision &+= 1
            yield &queuedSongs
        }
    }
    private var queuedSongs: [Track] = []
    /// Counts the changes of the queue, for whoever wants to notice them without keeping a copy to compare with.
    private(set) var queueRevision = 0
    public var remainingQueueDurationSeconds: Double {
        guard queue.indices.contains(currentQueueIndex) else { return 0 }
        let total = duration > 0 ? duration : queue[currentQueueIndex].effectiveDurationSeconds
        return queue.dropFirst(currentQueueIndex + 1).reduce(max(0, total - currentTime)) {
            $0 + max(0, $1.effectiveDurationSeconds)
        }
    }
    @Published public private(set) var currentQueueIndex: Int = 0
    @Published public private(set) var isShuffleEnabled: Bool = false
    @Published public private(set) var shuffleMode: ShuffleMode = .off
    public var isShuffled: Bool { shuffleMode != .off }
    @Published public var stopAfterCurrentTrack: Bool = false {
        didSet {
            guard stopAfterCurrentTrack != oldValue else { return }
            refreshPreloadedNextTrack()
            updateSystemNowPlaying(includeArtwork: false, reloadWidget: false)
        }
    }
    // A track ID identifies a recording, not an occurrence. Keep original positions
    // alongside shuffled entries, so repeats, edits and insertions survive unshuffle.
    private var originalPositions: [Int]?
    @Published public private(set) var savedQueues: [SavedQueue] = []
    @Published public private(set) var queueError: String?
    /// Why the last change of a bookmark or a saved loop was not kept.
    @Published private(set) var markProblem: String?
    /// A loop, not a bookmark: the practice page says it where the tap was.
    private(set) var markProblemIsAboutLoop = false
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

    private var isSyncingReplayGain = false

    @Published public var loudnessLevellingEnabled: Bool {
        didSet {
            userDefaults.set(loudnessLevellingEnabled, forKey: DefaultsKey.loudnessLevelling)
            if !isSyncingReplayGain {
                isSyncingReplayGain = true
                if loudnessLevellingEnabled && replayGainSettings.mode == .off {
                    replayGainSettings.mode = .auto
                } else if !loudnessLevellingEnabled && replayGainSettings.mode != .off {
                    replayGainSettings.mode = .off
                }
                isSyncingReplayGain = false
            }
            syncReplayGainSettingsToEngine()
            loudnessBackgroundPolicy.setLevellingEnabled(loudnessLevellingEnabled)
            if loudnessLevellingEnabled {
                startBackgroundLoudnessScan()
            } else {
                if enableSystemIntegration {
                    MobileLoudnessBackgroundScanner.cancelScheduledBackgroundProcessing()
                }
                Task { [weak self] in
                    await self?.stopBackgroundLoudnessScan()
                }
            }
        }
    }

    @Published public var replayGainSettings: ReplayGainSettings {
        didSet {
            let clampedPreamp = max(-12.0, min(12.0, replayGainSettings.preampDb))
            let clampedNonRG = max(-12.0, min(6.0, replayGainSettings.nonReplayGainPreampDb))
            if clampedPreamp != replayGainSettings.preampDb || clampedNonRG != replayGainSettings.nonReplayGainPreampDb {
                replayGainSettings.preampDb = clampedPreamp
                replayGainSettings.nonReplayGainPreampDb = clampedNonRG
                return
            }
            persistCodable(replayGainSettings, forKey: DefaultsKey.replayGainSettings)
            if !isSyncingReplayGain {
                isSyncingReplayGain = true
                let nextEnabled = replayGainSettings.mode != .off
                if loudnessLevellingEnabled != nextEnabled {
                    loudnessLevellingEnabled = nextEnabled
                }
                isSyncingReplayGain = false
            }
            syncReplayGainSettingsToEngine()
            let levellingEnabled = replayGainSettings.mode != .off
            loudnessBackgroundPolicy.setLevellingEnabled(levellingEnabled)
            if levellingEnabled {
                startBackgroundLoudnessScan()
            } else {
                if enableSystemIntegration {
                    MobileLoudnessBackgroundScanner.cancelScheduledBackgroundProcessing()
                }
                Task { [weak self] in
                    await self?.stopBackgroundLoudnessScan()
                }
            }
        }
    }

    @Published public var useSkipIntervalOnLockScreen: Bool {
        didSet {
            userDefaults.set(useSkipIntervalOnLockScreen, forKey: DefaultsKey.useSkipIntervalOnLockScreen)
            if enableSystemIntegration {
                nowPlayingController.setSkipIntervalCommandsEnabled(
                    useSkipIntervalOnLockScreen,
                    intervalSeconds: lockScreenSkipIntervalSeconds
                )
            }
        }
    }

    @Published public var lockScreenSkipIntervalSeconds: Double {
        didSet {
            let clamped = max(5.0, min(60.0, lockScreenSkipIntervalSeconds))
            if clamped != lockScreenSkipIntervalSeconds {
                lockScreenSkipIntervalSeconds = clamped
                return
            }
            userDefaults.set(lockScreenSkipIntervalSeconds, forKey: DefaultsKey.lockScreenSkipIntervalSeconds)
            if enableSystemIntegration {
                nowPlayingController.setSkipIntervalCommandsEnabled(
                    useSkipIntervalOnLockScreen,
                    intervalSeconds: lockScreenSkipIntervalSeconds
                )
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
    @Published public private(set) var sleepTimerRemainingSongs: Int? = nil
    @Published public var sleepTimerFadeOutSeconds: Double {
        didSet {
            let clamped = max(2.0, min(15.0, sleepTimerFadeOutSeconds))
            if abs(clamped - sleepTimerFadeOutSeconds) > 0.001 {
                sleepTimerFadeOutSeconds = clamped
                return
            }
            userDefaults.set(sleepTimerFadeOutSeconds, forKey: DefaultsKey.sleepTimerFadeOutSeconds)
            refreshPreloadedNextTrack()
        }
    }
    public var sleepTimerEndDate: Date? { sleepTimerTargetDate }
    public var hasActiveSleepTimer: Bool {
        sleepTimerMode != .off || sleepTimerRemainingSongs != nil
    }
    @Published public private(set) var lastPlaybackError: String?

    // MARK: - Wave M2 & Wave N Audio Lab, Speed, Loop, Bookmarks, Lyrics Sync & Gestures (100% Free)

    @Published public var isEQBypassedForCompare: Bool = false {
        didSet {
            applyActiveRouteEQToEngine()
            syncEQBypassToSharedGroup()
        }
    }
    @Published public var customEQPresets: [EQPreset] {
        didSet {
            persistCodable(customEQPresets, forKey: DefaultsKey.customEQPresets)
        }
    }
    @Published public var toneConsoleSettings: ToneConsoleSettings {
        didSet {
            persistCodable(toneConsoleSettings, forKey: DefaultsKey.toneConsoleSettings)
            applyActiveRouteEQToEngine()
        }
    }
    @Published public var nightContourSettings: NightContourSettings {
        didSet {
            if nightContourSettings.isEnabled && !oldValue.isEnabled && enableSystemIntegration {
                let liveVolume = max(0.02, min(1.0, Double(AVAudioSession.sharedInstance().outputVolume)))
                if abs(nightContourSettings.listeningVolumeLinear - liveVolume) > 0.015 {
                    nightContourSettings.listeningVolumeLinear = liveVolume
                    return
                }
            }
            persistCodable(nightContourSettings, forKey: DefaultsKey.nightContourSettings)
            engine.applyNightContourSettings(nightContourSettings)
            syncEngineDSPStagesToTelemetry()
        }
    }
    @Published public var earMatchPins: [EarMatchNotchPin] {
        didSet {
            persistCodable(earMatchPins, forKey: DefaultsKey.earMatchPins)
        }
    }
    @Published public var fineDigitalTrimDb: Double {
        didSet {
            let clamped = max(-24.0, min(0.0, fineDigitalTrimDb))
            if abs(clamped - fineDigitalTrimDb) > 0.001 {
                fineDigitalTrimDb = clamped
                return
            }
            let routeKey = Self.fineTrimRouteKey(kind: telemetry.outputRouteKind, deviceName: telemetry.outputRouteName)
            fineDigitalTrimByRoute[routeKey] = fineDigitalTrimDb
            let bareName = telemetry.outputRouteName.trimmingCharacters(in: .whitespacesAndNewlines)
            if !bareName.isEmpty, bareName != routeKey {
                fineDigitalTrimByRoute.removeValue(forKey: bareName)
            }
            persistCodable(fineDigitalTrimByRoute, forKey: DefaultsKey.fineDigitalTrimByRoute)
            engine.fineDigitalTrimDb = fineDigitalTrimDb
            syncEngineDSPStagesToTelemetry()
        }
    }
    @Published public var pauseFadeMilliseconds: Double {
        didSet {
            let clamped = max(12.0, min(500.0, pauseFadeMilliseconds))
            if abs(clamped - pauseFadeMilliseconds) > 0.01 {
                pauseFadeMilliseconds = clamped
                return
            }
            userDefaults.set(pauseFadeMilliseconds, forKey: DefaultsKey.pauseFadeMilliseconds)
            engine.pauseFadeMilliseconds = pauseFadeMilliseconds
        }
    }
    public var clippingMetrics: ClippingMetrics {
        get { metersState.clippingMetrics }
        set {
            if metersState.clippingMetrics != newValue {
                metersState.clippingMetrics = newValue
            }
        }
    }
    public var todayHearingDose: HearingDoseDailyRecord? {
        get { internalTodayHearingDose }
        set {
            internalTodayHearingDose = newValue
            if metersState.todayHearingDose != newValue {
                metersState.todayHearingDose = newValue
            }
            lastHearingDosePublishDate = Date()
        }
    }

    @Published public var artworkSwipeNavigatesAlbums: Bool {
        didSet {
            userDefaults.set(artworkSwipeNavigatesAlbums, forKey: DefaultsKey.artworkSwipeNavigatesAlbums)
        }
    }
    @Published public var pauseOnVolumeZero: Bool {
        didSet {
            userDefaults.set(pauseOnVolumeZero, forKey: DefaultsKey.pauseOnVolumeZero)
        }
    }
    @Published public var previousTrackRestartThresholdSeconds: Double {
        didSet {
            let clamped = max(1.0, min(10.0, previousTrackRestartThresholdSeconds))
            if abs(clamped - previousTrackRestartThresholdSeconds) > 0.001 {
                previousTrackRestartThresholdSeconds = clamped
                return
            }
            userDefaults.set(previousTrackRestartThresholdSeconds, forKey: DefaultsKey.previousTrackRestartThreshold)
        }
    }
    @Published public var bluetoothAutoResumeDeviceNames: Set<String> {
        didSet {
            persistCodable(Array(bluetoothAutoResumeDeviceNames).sorted(), forKey: DefaultsKey.bluetoothAutoResumeDevices)
        }
    }
    @Published public private(set) var queueUndoRevision: UInt64 = 0
    private struct EQScopedUndoSnapshot: Equatable {
        let route: AudioOutputRouteKind
        let deviceName: String?
        let routeSettings: EQSettings
        let deviceOverrideSettings: EQSettings?
    }
    @Published private var eqUndoHistoryByScope: [String: [EQScopedUndoSnapshot]] = [:]
    public var canUndoEQChange: Bool {
        canUndoEQChange(for: telemetry.outputRouteKind, deviceName: telemetry.outputRouteName)
    }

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
    /// The room response saved last time, while it is being read after the start of the app.
    private(set) var storedImpulseTask: Task<Void, Never>?
    /// The first song waits no longer than this for it. A file that is slow to read is heard as soon as it is ready.
    var storedImpulseWaitLimit: Duration = .seconds(1)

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

    @Published public var abLoopStartSeconds: Double? = nil {
        didSet { holdNextSongWhileLooping() }
    }
    @Published public var abLoopEndSeconds: Double? = nil {
        didSet { holdNextSongWhileLooping() }
    }
    private var loopHoldsNextSong = false
    public var isABLoopActive: Bool {
        guard let a = abLoopStartSeconds, let b = abLoopEndSeconds else { return false }
        return b > a + 0.25
    }

    @Published public private(set) var currentTrackBookmarks: [TrackBookmark] = []
    @Published public private(set) var currentTrackPracticeLoops: [TrackPracticeLoop] = []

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
            // The Lock Screen gave the cover away while it was hidden.
            if oldValue, !hideTrackTitleOnLockScreen, let currentTrack { loadArtworkAndLyricsAsync(for: currentTrack) }
        }
    }

    private var persistedLyricsOffsets: [String: Double] = [:]
    private var lastABLoopJumpWallTime: Date = .distantPast

    // MARK: - Wave M3 Multi-Queue Session Metadata & Queue Undo / Redo

    private struct QueueUndoSnapshot {
        let label: String
        /// Only the IDs: whole songs would keep a copy of a long queue for every step.
        var trackIDs: [UUID]
        /// The songs that left the queue with this change. All others are still in it when the step is undone.
        var leaving: [Track]
        let currentQueueIndex: Int
        let elapsedSeconds: Double
        let wasPlaying: Bool
        let repeatMode: RepeatMode
        let queueSourceLabel: String?
        let destination: (queue: SavedQueue, track: Track)?
        let isShuffleEnabled: Bool
        let shuffleMode: ShuffleMode
        var originalPositions: [Int]?
        let activeSavedQueueID: UUID?
        /// The change only touched songs around the one that plays. Undoing it leaves the music alone.
        let keepsPlayingSong: Bool
        /// How far the change itself moved the playing song within the queue.
        var indexShift = 0
        /// Undoing the change ends the album session it began.
        var startsAlbumSession = false
    }

    private var savedQueueSessionStates: [String: SavedQueueSessionState] = [:]
    private var savedQueueShuffleModes: [String: ShuffleMode] = [:]
    @Published public private(set) var queueUndoDescription: String? = nil
    /// True when the last change took songs out of the queue, so the queue shows an Undo button for it.
    private(set) var queueUndoOffersToast = false
    @Published public private(set) var queueRedoDescription: String? = nil
    private var undoStack: [QueueUndoSnapshot] = []
    private var redoStack: [QueueUndoSnapshot] = []
    /// A song takes more than a kilobyte. Fifteen queues of a large library would be a gigabyte, and iOS ends the app.
    static let mostSongsKeptForUndo = 50_000
    /// How many songs Undo and Redo hold on to.
    var songsKeptForUndo: Int { (undoStack + redoStack).reduce(0) { $0 + $1.leaving.count } }
    private var destinationUndoTask: Task<Void, Never>?
    private var resumeWriteTask: Task<Void, Never>?
    private(set) var lastSaveBeforeSleep: Task<Void, Never>?
    private var playWriteTask: Task<Void, Never>?
    private var savedQueueWriteTask: Task<Void, Never>?
    private var restoreTask: Task<Void, Never>?
    private var playbackGeneration = 0 {
        // Nobody waits for that song any more. Skipping through ten of them would load all ten.
        didSet { serverFetch?.cancel() }
    }
    private var serverFetch: Task<Track?, any Error>?
    private var flowArrangeGeneration = 0
    private var activeAuditionSnapshot: MobilePlaybackAuditionSnapshot? = nil
    private var activeAuditionShuffleMode: ShuffleMode = .off
    lazy var privateListen = MobilePrivateListenCoordinator(player: self)
    public var hasPrivateAudition: Bool { !activeAuditionTokens.isEmpty }
    func containsAudition(_ token: UUID) -> Bool { activeAuditionTokens.contains(token) }
    public func restoreRouteEQ() { applyActiveRouteEQToEngine() }

    private(set) var isChangingPracticeLoop = false
    static func shouldJumpForPractice(engineArmed: Bool, transitioning: Bool) -> Bool {
        !engineArmed && !transitioning
    }

    func armPractice(_ loop: TrackPracticeLoop, drive: PracticeDrive, plan: TrainingPlan?) async throws {
        guard !isChangingPracticeLoop, !hasPrivateAudition, currentTrack?.id == loop.trackID,
              TrackPracticeLoop.isValidRange(start: loop.startSeconds, end: loop.endSeconds,
                                              trackDuration: effectivePracticeLoopDuration) else {
            throw MobileMusicError.invalid
        }
        isChangingPracticeLoop = true
        defer { isChangingPracticeLoop = false }
        _ = try await engine.applyDrive(drive)
        do {
            try await engine.arm(loop: loop, plan: plan)
            abLoopStartSeconds = loop.startSeconds
            abLoopEndSeconds = loop.endSeconds
            syncEngineDSPStagesToTelemetry()
        } catch {
            await engine.restorePracticePlayback()
            clearABLoop()
            throw error
        }
    }

    func restorePractice() async {
        guard !isChangingPracticeLoop else { return }
        isChangingPracticeLoop = true
        defer { isChangingPracticeLoop = false }
        await engine.restorePracticePlayback()
        clearABLoop()
        syncEngineDSPStagesToTelemetry()
    }

    @Published private var activeAuditionTokens: Set<UUID> = []
    public var canUndoQueueMutation: Bool { !undoStack.isEmpty }
    public var canRedoQueueMutation: Bool { !redoStack.isEmpty }
    public var hasCapturedAuditionSnapshot: Bool { activeAuditionSnapshot != nil }
    public var capturedAuditionSnapshot: MobilePlaybackAuditionSnapshot? { activeAuditionSnapshot }

    // MARK: - Additional Published UI State

    @Published public private(set) var playbackStatus: PlaybackStatus = .stopped
    @Published public var repeatMode: RepeatMode = .off {
        didSet { if repeatMode != oldValue { persistImplicitSession() } }
    }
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
    public let albumSessionController: MobileAlbumSessionController
    private let database: LibraryDatabase?
    private let musicDirectoryURL: URL
    private let userDefaults: UserDefaults
    /// Settings of their own for the place in the song. iOS writes a file of settings as a whole, and the one with the
    /// queue of 50,000 songs has more than 2 MB. The place is noted every ten seconds.
    internal let placeDefaults: UserDefaults
    /// Dedicated file storing `MobileImplicitSessionSnapshot` outside App Group `UserDefaults`
    /// so large queues (50k+ tracks) never bloat `cfprefsd` plists or trigger whole-plist rewrites.
    internal let sessionStorageURL: URL?
    private let nowPlayingController: NowPlayingController
    /// The radio, which shares the Lock Screen, headphone buttons and sleep timer with songs.
    weak var liveRadio: MobileRadioStore?
    /// The music servers. The saved queue brings their songs back, and one whose file is gone is fetched when it is played.
    weak var musicServer: MobileOpenSubsonicStore?
    private final class LoudnessBackgroundPolicyBox: @unchecked Sendable {
        private let lock = NSLock()
        private var levellingEnabled: Bool
        private var stoppedByUser: Bool = false

        init(levellingEnabled: Bool) {
            self.levellingEnabled = levellingEnabled
        }

        var allowsBackgroundScheduling: Bool {
            lock.withLock { levellingEnabled && !stoppedByUser }
        }

        func setLevellingEnabled(_ enabled: Bool) {
            lock.withLock {
                levellingEnabled = enabled
                if enabled {
                    stoppedByUser = false
                }
            }
        }

        func setStoppedByUser(_ stopped: Bool) {
            lock.withLock { stoppedByUser = stopped }
        }
    }

    private let loudnessScanner: MobileLoudnessBackgroundScanner?
    private let loudnessBackgroundPolicy: LoudnessBackgroundPolicyBox
    private var loudnessScanStart: Task<Void, Never>?
    /// What was measured since the app started. The lists on screen keep the copies of the songs they were made with.
    private var measuredLoudness: [UUID: (gain: Double, peak: Double, at: Date)] = [:]
    private let enableSystemIntegration: Bool
    private let logger = Logger(subsystem: "audio.sonokeep.mac", category: "MobilePlayback")

    @Published private(set) var scrobbleSettings = MobileScrobbleSettings()
    /// Keys that were typed but not saved, until the page is open again. Never written anywhere.
    @Published var unsavedScrobbleSettings: MobileScrobbleSettings?
    @Published public private(set) var pendingScrobbles: [ScrobbleQueueItem] = []
    @Published public private(set) var syncingScrobbles = false
    @Published private(set) var scrobbleMessage: String?
    public var pendingScrobbleCount: Int { pendingScrobbles.count }
    public var scrobbleStatusSummary: String {
        let active = scrobbleSettings.activeServices
        if active.isEmpty { return String(localized: "Off") }
        return active.map { $0 == .lastFM ? String(localized: "Last.fm") : String(localized: "ListenBrainz") }.joined(separator: " · ")
    }

    private var scrobbleManager: ScrobbleManager?
    private var scrobbleTransport: MobileScrobbleTransport?
    private var scrobbleTask: Task<Void, Never>?
    private var scrobbleGeneration = 0
    private var scrobbleSyncID = 0
    private var scrobbleBaseline = 0.0
    private var hasScrobbledCurrentPlay = false

    // Local history uses a separate threshold (30s or 50%).
    private var playSessionTrackID: UUID?
    private var playSessionAccumulatedSeconds: Double = 0.0
    private var playSessionLastTickWallTime: Date?
    private var playSessionHasRecordedPlay: Bool = false
    private var playSessionIsRecordingThreshold: Bool = false
    private var playSessionRecordedAt: Date?

    // Sleep timer state
    private var sleepTimerTargetDate: Date?
    private var sleepTimerMonotonicDeadline: ContinuousClock.Instant?
    private var sleepTimerPausedRemainingSeconds: Double?
    private var sleepTimerTickTask: Task<Void, Never>?
    private var sleepFadeTriggered: Bool = false
    internal private(set) var isAppInBackground: Bool = false
    internal private(set) var backgroundSaveTask: Task<Void, Never>?

    // Async asset loading & lifecycle observers
    private var assetLoadTask: Task<Void, Never>?
    private var lyricsLoadTask: Task<Void, Never>?
    private var loadedArtworkHash: String?
    /// The cover that the colours of the player and the picture of the widgets belong to.
    private var colouredArtworkHash: String?
    private var lastLoadedLyricsTrackID: UUID?
    private var persistSavedQueueTask: Task<Void, Never>?
    private var savedQueueSwitchGeneration: Int = 0
    private var musicRequests = 0
    /// When the queue was heard to its end, and on which output.
    private var heardToTheEnd: (generation: Int, request: Int, at: Date, output: String)?
    private var currentWidgetArtworkPath: String?
    private let privateNowPlayingTrack = Track(filePath: "", title: "SonoKeep")
    private var lastWidgetReloadDate: Date = .distantPast
    private var widgetReloadTask: Task<Void, Never>?
    private var lastNowPlayingProgressCheck: Date = .distantPast
    /// What the Lock Screen was told last, and when.
    private var toldNowPlayingPlace: (seconds: Double, at: Date) = (0, .distantPast)
    private var lastLoopCardRenewal: Date = .distantPast
    private var lastNotedPositionAt = Date.distantPast
    private var lifecycleObservers: [NSObjectProtocol] = []
    private var outputVolumeObservation: NSKeyValueObservation?
    private var cachedOutputVolume: Double = 0.5
    private var cachedDayKeyValue: String = ""
    private var cachedDayKeyStart: Date = .distantPast
    private var cachedDayKeyEnd: Date = .distantPast
    private var internalTodayHearingDose: HearingDoseDailyRecord? = nil
    private var lastHearingDosePublishDate: Date = .distantPast
    private var implicitSessionPersistWorkItem: DispatchWorkItem?
    private var fineDigitalTrimByRoute: [String: Double] = [:]
    private var pendingHearingDoseSeconds: Double = 0.0
    private var pendingHearingDoseSPLWeightedSeconds: Double = 0.0
    private var lastHearingDoseFlushDate: Date = .distantPast
    private var hearingDoseFlushTask: Task<Void, Never>?
    private var hearingDoseResetGeneration: UInt64 = 0
    private var activeSleepTimerBadgeKey: String? = nil

    // MARK: - Initialization

    public init(
        database: LibraryDatabase? = nil,
        engine: MobileAudioEngine? = nil,
        musicDirectoryURL: URL = MobileAppGroup.musicDirectoryURL,
        userDefaults: UserDefaults = .standard,
        legacyDefaults: UserDefaults? = .standard,
        enableSystemIntegration: Bool = true,
        placeDefaults: UserDefaults? = nil,
        sessionStorageURL: URL? = nil,
        syncInitialBackgroundState: Bool? = nil
    ) {
        self.musicDirectoryURL = musicDirectoryURL
        self.userDefaults = userDefaults
        if let placeDefaults {
            self.placeDefaults = placeDefaults
        } else if userDefaults === UserDefaults.standard || enableSystemIntegration {
            self.placeDefaults = UserDefaults(suiteName: "audio.sonokeep.mobile.place") ?? userDefaults
        } else {
            self.placeDefaults = userDefaults
        }
        if let sessionStorageURL {
            self.sessionStorageURL = sessionStorageURL
        } else if enableSystemIntegration {
            self.sessionStorageURL = MobileAppGroup.containerURL.appendingPathComponent("implicit-session.json", isDirectory: false)
        } else {
            self.sessionStorageURL = nil
        }
        self.enableSystemIntegration = enableSystemIntegration

        if let injectedDB = database {
            self.database = injectedDB
        } else {
            self.database = try? LibraryDatabase(url: MobileAppGroup.databaseURL)
        }

        let resolvedEngine = engine ?? MobileAudioEngine(enableAudioSession: enableSystemIntegration)
        self.engine = resolvedEngine
        self.albumSessionController = MobileAlbumSessionController(database: self.database)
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

        let initialLoudnessEnabled: Bool
        if userDefaults.object(forKey: DefaultsKey.loudnessLevelling) != nil {
            initialLoudnessEnabled = userDefaults.bool(forKey: DefaultsKey.loudnessLevelling)
        } else {
            initialLoudnessEnabled = true
        }
        let resolvedLoudnessEnabled: Bool
        if let storedRG = Self.loadCodable(ReplayGainSettings.self, from: userDefaults, key: DefaultsKey.replayGainSettings) {
            self.replayGainSettings = storedRG
            resolvedLoudnessEnabled = storedRG.mode != .off
        } else {
            resolvedLoudnessEnabled = initialLoudnessEnabled
            self.replayGainSettings = ReplayGainSettings(
                mode: initialLoudnessEnabled ? .auto : .off,
                preampDb: 0.0,
                nonReplayGainPreampDb: -4.0,
                preventClipping: true
            )
        }
        self.loudnessLevellingEnabled = resolvedLoudnessEnabled
        self.loudnessBackgroundPolicy = LoudnessBackgroundPolicyBox(levellingEnabled: resolvedLoudnessEnabled)

        self.useSkipIntervalOnLockScreen = userDefaults.bool(forKey: DefaultsKey.useSkipIntervalOnLockScreen)
        let storedSkipInterval = userDefaults.double(forKey: DefaultsKey.lockScreenSkipIntervalSeconds)
        self.lockScreenSkipIntervalSeconds = storedSkipInterval >= 5.0 ? min(60.0, storedSkipInterval) : 15.0

        let storedSleepFade = userDefaults.double(forKey: DefaultsKey.sleepTimerFadeOutSeconds)
        self.sleepTimerFadeOutSeconds = storedSleepFade >= 2.0 ? min(15.0, storedSleepFade) : 5.0

        Self.migrateLegacyWaveNDefaultsIfNeeded(
            in: userDefaults,
            legacyDefaults: legacyDefaults,
            currentRouteKind: resolvedEngine.currentRouteKind,
            currentRouteName: resolvedEngine.currentRouteName
        )
        self.customEQPresets = Self.loadCodable([EQPreset].self, from: userDefaults, key: DefaultsKey.customEQPresets) ?? []
        self.toneConsoleSettings = Self.loadCodable(ToneConsoleSettings.self, from: userDefaults, key: DefaultsKey.toneConsoleSettings) ?? .flat
        self.nightContourSettings = Self.loadCodable(NightContourSettings.self, from: userDefaults, key: DefaultsKey.nightContourSettings) ?? NightContourSettings()
        self.earMatchPins = Self.loadCodable([EarMatchNotchPin].self, from: userDefaults, key: DefaultsKey.earMatchPins) ?? []
        let initialFineTrimMap = Self.loadCodable([String: Double].self, from: userDefaults, key: DefaultsKey.fineDigitalTrimByRoute) ?? [:]
        self.fineDigitalTrimByRoute = initialFineTrimMap
        let storedTrim = Self.resolvedFineTrimDb(
            from: initialFineTrimMap,
            kind: resolvedEngine.currentRouteKind,
            deviceName: resolvedEngine.currentRouteName
        )
        self.fineDigitalTrimDb = max(-24.0, min(0.0, storedTrim))
        let storedPauseFade = userDefaults.double(forKey: DefaultsKey.pauseFadeMilliseconds)
        self.pauseFadeMilliseconds = storedPauseFade >= 12.0 ? min(500.0, storedPauseFade) : 12.0

        self.artworkSwipeNavigatesAlbums = userDefaults.bool(forKey: DefaultsKey.artworkSwipeNavigatesAlbums)
        self.pauseOnVolumeZero = userDefaults.bool(forKey: DefaultsKey.pauseOnVolumeZero)
        let storedRestartThreshold = userDefaults.double(forKey: DefaultsKey.previousTrackRestartThreshold)
        self.previousTrackRestartThresholdSeconds = storedRestartThreshold >= 1.0 ? min(10.0, storedRestartThreshold) : 3.0
        let storedBTDevices = Self.loadCodable([String].self, from: userDefaults, key: DefaultsKey.bluetoothAutoResumeDevices) ?? []
        self.bluetoothAutoResumeDeviceNames = Set(storedBTDevices)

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
        self.savedQueueShuffleModes = Self.loadCodable([String: ShuffleMode].self, from: userDefaults, key: DefaultsKey.savedQueueShuffleModes) ?? [:]

        // The app ended during an Album Session, which had switched these off.
        if let before = Self.loadCodable(AlbumSessionPlaybackState.self, from: userDefaults, key: DefaultsKey.settingsBeforeAlbumSession) {
            // One that is on again was turned on in Settings during the session.
            if before.crossfadeEnabled { self.crossfadeEnabled = true }
            if before.skipSilenceEnabled { self.transitionSettings.skipSilenceEnabled = true }
            userDefaults.set(self.crossfadeEnabled, forKey: DefaultsKey.crossfadeEnabled)
            persistCodable(self.transitionSettings, forKey: DefaultsKey.transitionIntelligence)
            userDefaults.removeObject(forKey: DefaultsKey.settingsBeforeAlbumSession)
        }

        // Sync initial engine config
        self.engine.crossfadeEnabled = self.crossfadeEnabled
        self.engine.crossfadeDurationSeconds = self.crossfadeDurationSeconds
        self.engine.matchUSBDACSampleRate = self.matchUSBDACSampleRate
        self.engine.transitionIntelligenceSettings = self.transitionSettings
        self.engine.applyNightContourSettings(self.nightContourSettings)
        self.engine.fineDigitalTrimDb = self.fineDigitalTrimDb
        self.engine.pauseFadeMilliseconds = self.pauseFadeMilliseconds
        self.engine.applyStereoMatrixSettings(self.stereoMatrixSettings)
        self.engine.applyConvolutionSettings(self.convolutionSettings)
        loadStoredImpulseResponse()
        self.engine.setPlaybackRate(self.playbackRate, preservePitch: self.preservePitch)
        self.telemetry = MobilePlaybackTelemetry(
            outputRouteName: self.engine.currentRouteName,
            outputRouteKind: self.engine.currentRouteKind,
            outputSampleRateHz: self.engine.configuredSampleRateHz,
            audioSessionSampleRateHz: self.engine.audioSessionReportedSampleRateHz,
            activeDSPStages: self.engine.activeDSPStageLabels(),
            isUSBDACSampleRateMatching: self.matchUSBDACSampleRate
        )

        configureScrobbles(MobileScrobbleSettings.restore(from: userDefaults))
        self.albumSessionController.onPauseBetweenSidesChanged = { [weak self] in
            self?.refreshPreloadedNextTrack()
        }
        wireEngineCallbacks()
        syncReplayGainSettingsToEngine()
        applyActiveRouteEQToEngine()
        syncEQBypassToSharedGroup()
        syncSleepTimerLiveSnapshot()

        if syncInitialBackgroundState ?? enableSystemIntegration {
            syncInitialBackgroundStateIfNeeded()
        }
        if enableSystemIntegration {
            wireRemoteCommands()
            installLifecycleObservers()
            let capturedDB = self.database
            let capturedPolicy = self.loudnessBackgroundPolicy
            MobileLoudnessBackgroundScanner.isLoudnessLevelingEnabled = {
                capturedPolicy.allowsBackgroundScheduling
            }
            MobileLoudnessBackgroundScanner.registerBackgroundTask { capturedDB }
        }

        Task { @MainActor [weak self] in
            await self?.refreshSavedQueues()
            await self?.refreshTodayHearingDose()
        }
    }

    deinit {
        scrobbleTask?.cancel()
        scrobbleTransport?.session.invalidateAndCancel()
        sleepTimerTickTask?.cancel()
        assetLoadTask?.cancel()
        lyricsLoadTask?.cancel()
        implicitSessionPersistWorkItem?.cancel()
        outputVolumeObservation?.invalidate()
        for obs in lifecycleObservers {
            NotificationCenter.default.removeObserver(obs)
        }
    }

    // MARK: - Core Playback Actions (`MobilePlaybackControlling`)

    private func persistImplicitSession(immediate: Bool = false) {
        implicitSessionPersistWorkItem?.cancel()
        implicitSessionPersistWorkItem = nil
        guard queue.indices.contains(currentQueueIndex) else { return }
        let snapshot = MobileImplicitSessionSnapshot(
            queueTrackIDs: queue.map(\.id), currentQueueIndex: currentQueueIndex,
            elapsedSeconds: currentTime.isFinite ? max(0, currentTime) : 0,
            isShuffleEnabled: isShuffleEnabled, repeatMode: repeatMode,
            activeSavedQueueID: activeSavedQueueID, queueSourceLabel: queueSourceLabel,
            updatedAt: Date(), originalPositions: originalPositions,
            shuffleMode: shuffleMode,
            serverSongs: musicServer?.savedSongs(in: queue)
        )
        let defaults = userDefaults
        let key = DefaultsKey.implicitSession
        let fileURL = sessionStorageURL
        let workItem = DispatchWorkItem {
            guard let data = try? JSONEncoder().encode(snapshot) else { return }
            if let fileURL {
                let dir = fileURL.deletingLastPathComponent()
                try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                do {
                    try data.write(to: fileURL, options: .atomic)
                    if defaults.object(forKey: key) != nil {
                        defaults.removeObject(forKey: key)
                    }
                } catch {
                    defaults.set(data, forKey: key)
                }
            } else {
                defaults.set(data, forKey: key)
            }
        }
        implicitSessionPersistWorkItem = workItem
        if immediate {
            MobilePlaybackPersistenceQueue.queue.async(execute: workItem)
        } else {
            MobilePlaybackPersistenceQueue.queue.asyncAfter(deadline: .now() + .milliseconds(500), execute: workItem)
        }
    }

    /// Keeps the place in a long song every ten seconds, so an empty battery or a crash doesn't lose it.
    /// The whole queue is only saved when it changes, on pause and when the app leaves the screen.
    private func notePosition(_ seconds: Double) {
        guard isPlaying, seconds.isFinite, let track = currentTrack,
              Date().timeIntervalSince(lastNotedPositionAt) >= 10 else { return }
        lastNotedPositionAt = Date()
        Self.notePosition(seconds, of: track.id, at: lastNotedPositionAt, in: placeDefaults)
    }

    static func notePosition(_ seconds: Double, of trackID: UUID, at date: Date, in defaults: UserDefaults) {
        defaults.set(["track": trackID.uuidString, "seconds": seconds, "date": date], forKey: DefaultsKey.notedPosition)
    }

    private static func notedPosition(
        for trackID: UUID,
        after cutoff: Date,
        in defaults: UserDefaults
    ) -> (seconds: Double, date: Date)? {
        guard let noted = defaults.dictionary(forKey: DefaultsKey.notedPosition),
              noted["track"] as? String == trackID.uuidString,
              let date = noted["date"] as? Date, date > cutoff,
              let seconds = noted["seconds"] as? Double, seconds.isFinite else { return nil }
        return (seconds, date)
    }

    /// The position to go back to: the noted one if it's newer than the saved session and belongs to the same song.
    static func elapsedToRestore(_ snapshot: MobileImplicitSessionSnapshot, in defaults: UserDefaults) -> Double {
        elapsedToRestore(snapshot, in: defaults, fallbackDefaults: nil)
    }

    static func elapsedToRestore(
        _ snapshot: MobileImplicitSessionSnapshot,
        in placeDefaults: UserDefaults,
        fallbackDefaults: UserDefaults?
    ) -> Double {
        guard snapshot.queueTrackIDs.indices.contains(snapshot.currentQueueIndex) else {
            return snapshot.elapsedSeconds
        }
        let trackID = snapshot.queueTrackIDs[snapshot.currentQueueIndex]
        let primary = notedPosition(for: trackID, after: snapshot.updatedAt, in: placeDefaults)
        let fallback: (seconds: Double, date: Date)? = {
            guard let fallbackDefaults, fallbackDefaults !== placeDefaults else { return nil }
            return notedPosition(for: trackID, after: snapshot.updatedAt, in: fallbackDefaults)
        }()
        switch (primary, fallback) {
        case (let p?, let f?):
            return p.date >= f.date ? p.seconds : f.seconds
        case (let p?, nil):
            return p.seconds
        case (nil, let f?):
            return f.seconds
        case (nil, nil):
            return snapshot.elapsedSeconds
        }
    }

    public func checkpointSession() {
        persistImplicitSession(immediate: true)
        saveResumePosition()
    }

    private func saveResumePosition() {
        guard let track = currentTrack, currentTime >= 15, duration - currentTime >= 15 else { return }
        writeResumePosition(trackID: track.id, seconds: currentTime)
    }

    // Serialize writes so a delayed pause never resurrects a completed track.
    private func writeResumePosition(trackID: UUID, seconds: Double?) {
        guard let database else { return }
        let previous = resumeWriteTask
        resumeWriteTask = Task { @MainActor [weak self] in
            await previous?.value
            do {
                try await database.updateResumePosition(trackID: trackID, seconds: seconds)
                NotificationCenter.default.post(
                    name: .sonoKeepMobileTrackMetadataDidChange, object: self,
                    userInfo: [MobileTrackDeltaUserInfoKey.trackID: trackID,
                               MobileTrackDeltaUserInfoKey.resumePosition: seconds ?? 0]
                )
            } catch {
                self?.queueError = String(localized: "Couldn’t save your listening position.")
            }
        }
    }

    func waitForPendingQueueWrites() async {
        await playWriteTask?.value
        await savedQueueWriteTask?.value
        await resumeWriteTask?.value
        await destinationUndoTask?.value
    }

    /// The library's songs, once it has been read. Reading a queue of 50,000 songs from the disk takes as long as
    /// reading the library, and the start of the app did both, one after the other.
    var songsInLibrary: (([UUID]) -> [Track]?)?

    /// The last queue is so long that the library should be read first. A song takes about 40 bytes here.
    var hasLongSessionToRestore: Bool {
        guard queue.isEmpty else { return false }
        if let fileURL = sessionStorageURL,
           let attrs = try? FileManager.default.attributesOfItem(atPath: fileURL.path),
           let size = attrs[.size] as? NSNumber,
           size.int64Value > 100_000 {
            return true
        }
        return (userDefaults.data(forKey: DefaultsKey.implicitSession)?.count ?? 0) > 100_000
    }

    /// Decodes both the file-backed implicit session and any `UserDefaults` fallback (written when
    /// disk storage fails, e.g. device full) and returns whichever snapshot has the newer `updatedAt`.
    internal nonisolated static func loadImplicitSessionSnapshot(
        fileURL: URL?,
        defaultsData: Data?
    ) -> MobileImplicitSessionSnapshot? {
        let decoder = JSONDecoder()
        let fileSnapshot: MobileImplicitSessionSnapshot? = fileURL.flatMap { url in
            guard let fileData = try? Data(contentsOf: url) else { return nil }
            return try? decoder.decodeStored(MobileImplicitSessionSnapshot.self, from: fileData)
        }
        let defaultsSnapshot: MobileImplicitSessionSnapshot? = defaultsData.flatMap { data in
            try? decoder.decode(MobileImplicitSessionSnapshot.self, from: data)
        }
        switch (fileSnapshot, defaultsSnapshot) {
        case (let file?, let defaults?):
            return file.updatedAt >= defaults.updatedAt ? file : defaults
        case (let file?, nil):
            return file
        case (nil, let defaults?):
            return defaults
        case (nil, nil):
            return nil
        }
    }

    /// Callers that arrive while the session is being restored wait for the same restore.
    public func restoreLastSessionIfNeeded() async {
        if let restoreTask {
            await restoreTask.value
            return
        }
        let task = Task { @MainActor in await self.restoreLastSession() }
        restoreTask = task
        await task.value
        restoreTask = nil
    }

    /// Waits until the last session handed over is on the disk.
    func waitForSavedSession() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            MobilePlaybackPersistenceQueue.queue.async {
                continuation.resume()
            }
        }
    }

    private func restoreLastSession() async {
        await waitForSavedSession()
        let fileURL = sessionStorageURL
        let defaultsData = userDefaults.data(forKey: DefaultsKey.implicitSession)
        // A long queue takes several frames to read.
        let session = await Task.detached(priority: .userInitiated) {
            Self.loadImplicitSessionSnapshot(fileURL: fileURL, defaultsData: defaultsData)
        }.value
        guard queue.isEmpty, let database, let snapshot = session, !snapshot.queueTrackIDs.isEmpty else { return }
        let generation = savedQueueSwitchGeneration
        do {
            var tracks: [Track]
            if let known = self.songsInLibrary?(snapshot.queueTrackIDs) {
                tracks = known
            } else {
                tracks = try await database.fetchTracks(ids: snapshot.queueTrackIDs, includeBlobs: false)
            }
            if let saved = snapshot.serverSongs, let musicServer {
                let fromServer = await musicServer.songsAgain(saved, for: self)
                tracks = Self.inSavedOrder(snapshot.queueTrackIDs, library: tracks, fromServer: fromServer)
            }
            await self.refreshSavedQueues()
            guard self.queue.isEmpty, generation == self.savedQueueSwitchGeneration, !tracks.isEmpty else { return }
            let available = Set(tracks.map(\.id))
            let indices = snapshot.queueTrackIDs.indices.filter { available.contains(snapshot.queueTrackIDs[$0]) }
            let index = min(max(0, snapshot.currentQueueIndex), snapshot.queueTrackIDs.count - 1)
            let restored = min(indices.prefix { $0 < index }.count, tracks.count - 1)
            let limit = max(0, tracks[restored].effectiveDurationSeconds)
            let elapsed = indices[restored] == index
                ? min(limit, max(0, Self.elapsedToRestore(snapshot, in: self.placeDefaults, fallbackDefaults: self.userDefaults)))
                : 0
            self.queue = tracks
            self.currentQueueIndex = restored
            self.currentTime = elapsed
            self.isShuffleEnabled = snapshot.isShuffleEnabled
            self.shuffleMode = snapshot.shuffleMode ?? (snapshot.isShuffleEnabled ? .tracks : .off)
            if snapshot.isShuffleEnabled, let original = snapshot.originalPositions,
               original.count == snapshot.queueTrackIDs.count {
                self.originalPositions = indices.map { original[$0] }
            } else {
                self.originalPositions = snapshot.isShuffleEnabled ? Array(tracks.indices) : nil
            }
            let saved = self.savedQueues.first { $0.id == snapshot.activeSavedQueueID }
            self.activeSavedQueueID = saved?.id
            self.queueSourceLabel = snapshot.activeSavedQueueID == nil ? snapshot.queueSourceLabel : saved?.name
            self.repeatMode = snapshot.repeatMode
            await self.startPlayingCurrentQueueIndex(startAtSeconds: elapsed, startPaused: true)
        } catch {
            self.queueError = String(localized: "Couldn’t restore the last listening session.")
        }
    }

    /// The songs of the library and of a server in the order of the saved queue. Those that neither has are left out.
    nonisolated static func inSavedOrder(_ ids: [UUID], library: [Track], fromServer: [UUID: Track]) -> [Track] {
        guard !fromServer.isEmpty else { return library }
        var songs = fromServer
        for track in library { songs[track.id] = track }
        return ids.compactMap { songs[$0] }
    }

    /// Something the listener asked to hear.
    struct MusicRequest {
        fileprivate let number: Int
    }

    /// Called when the listener asks for music. A song that first has to come from a server or out of another app takes
    /// a while, and by then something else may have been started. Only the newest request may begin to play.
    @discardableResult
    func beginMusicRequest() -> MusicRequest {
        musicRequests &+= 1
        return MusicRequest(number: musicRequests)
    }

    func isNewest(_ request: MusicRequest) -> Bool {
        request.number == musicRequests
    }

    // Keep the two-argument protocol witness for existing playback clients.
    public func play(tracks: [Track], startingAt index: Int) async {
        await play(tracks: tracks, startingAt: index, sourceLabel: nil)
    }

    public func play(tracks: [Track], startingAt index: Int, sourceLabel: String? = nil) async {
        await play(tracks: tracks, startingAt: index, sourceLabel: sourceLabel, elapsedSeconds: 0)
    }

    public func play(
        tracks: [Track],
        startingAt index: Int,
        sourceLabel: String?,
        elapsedSeconds: Double,
        startPaused: Bool = false
    ) async {
        guard !tracks.isEmpty else { return }
        beginMusicRequest()
        let safeIndex = max(0, min(tracks.count - 1, index))
        isMiniPlayerDismissed = false
        stopEarMatchPreview()

        if albumSessionController.isSessionActive {
            _ = albumSessionController.endSessionSynchronouslyAndPersist(playback: self)
        }
        leavePrivateAudition()
        if engine.isEngineLoopArmed || engine.practiceDrive != .unity { await restorePractice() }
        finalizePlaySessionDurationIfNeeded()
        storeSavedQueuePlaceBeforeLeaving()

        if !queue.isEmpty {
            captureQueueUndoSnapshot(label: String(localized: "Replace Queue"), leaving: songsLeaving(for: tracks))
        }
        saveResumePosition()
        queueSourceLabel = sourceLabel
        // Starting an explicit new queue replaces the active saved queue selection
        // (existing saved queues remain intact in SQLite).
        savedQueueSwitchGeneration += 1
        activeSavedQueueID = nil
        isShuffleEnabled = false
        shuffleMode = .off
        originalPositions = nil
        queue = tracks
        currentQueueIndex = safeIndex
        lastPlaybackError = nil

        await startPlayingCurrentQueueIndex(startAtSeconds: elapsedSeconds, startPaused: startPaused)
    }

    /// Music that the listener starts ends a preview or a blind test. Its page must not bring back the old queue afterwards.
    private func leavePrivateAudition() {
        activeAuditionSnapshot = nil
        activeAuditionTokens.removeAll()
        engine.lockedPrivateAuditionSampleRateHz = nil
        privateListen.cancel()
    }

    public func playQueueIndex(_ index: Int) async {
        await playQueueIndex(index, from: 0.0)
    }

    private func playQueueIndex(_ index: Int, from seconds: Double) async {
        guard queue.indices.contains(index) else { return }
        beginMusicRequest()
        isMiniPlayerDismissed = false
        stopEarMatchPreview()
        leavePrivateAudition()
        finalizePlaySessionDurationIfNeeded()
        guard queue.indices.contains(index) else { return }
        saveResumePosition()
        currentQueueIndex = index
        lastPlaybackError = nil
        await startPlayingCurrentQueueIndex(startAtSeconds: seconds, startPaused: false)
    }

    /// Goes back to a song that a page is still about, although the music has moved on. The queue stays as it is.
    /// A song that has left it meanwhile comes in behind the one that plays.
    func returnToSong(_ track: Track, at seconds: Double) async {
        var place = Self.occurrence(of: track.id, in: queue.map(\.id), nearest: currentQueueIndex)
        if place == nil {
            enqueueNext([track])
            place = Self.occurrence(of: track.id, in: queue.map(\.id), nearest: currentQueueIndex)
        }
        guard let place else { return }
        await playQueueIndex(place, from: max(0.0, seconds))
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
        guard !hasPrivateAudition && !engine.isPrivateAuditionActive else { return }
        pauseIntentCount &+= 1
        recordListeningWallClockTick()
        flushPendingHearingDoseIfNeeded(force: true)
        pauseSleepTimerCountdownIfNeeded()
        albumSessionController.handlePaused()
        let engineStatusBefore = engine.status
        engine.pause()
        isPlaying = false
        playbackStatus = currentTrack == nil ? .stopped : .paused
        if engine.status == engineStatusBefore {
            checkpointSession()
            updateSystemNowPlaying(includeArtwork: false, reloadWidget: true)
        }
        Task { @MainActor in
            await persistActiveSavedQueueSnapshotIfNeeded()
        }
    }

    public func resumePlayback() {
        stopEarMatchPreview()
        if privateListen.isActive {
            privateListen.cancel()
            Task {
                await privateListen.waitForRestoration()
                if !hasPrivateAudition && !engine.isPrivateAuditionActive { resumePlayback() }
            }
            return
        }
        guard !hasPrivateAudition && !engine.isPrivateAuditionActive else { return }
        guard currentTrack != nil else { return }
        isMiniPlayerDismissed = false
        if playbackStatus == .stopped || engine.status == .stopped {
            if queue.indices.contains(currentQueueIndex) {
                // The place shown on the page counts: a song whose file was missing for a while keeps it.
                let place = currentTime
                Task { @MainActor in
                    await startPlayingCurrentQueueIndex(startAtSeconds: place, startPaused: false)
                }
            }
            return
        }
        if engine.hasPlayedToEnd {
            // The sleep timer stopped the music between two songs. Nothing is left of the one that was heard.
            Task { @MainActor in
                if nextTrackCandidate() != nil {
                    await handleStreamCompleted(pauseMarkBeforeAdvance: pauseIntentCount, askedByListener: true)
                    // Between two sides an Album Session waits for Play, and that was just pressed.
                    if albumSessionController.pendingSideBreakLabel != nil {
                        albumSessionController.resumeAfterSideBreak(playback: self)
                    }
                } else {
                    await startPlayingCurrentQueueIndex(startAtSeconds: 0.0, startPaused: false)
                }
            }
            return
        }
        if currentTime == 0, let currentTrack {
            writeResumePosition(trackID: currentTrack.id, seconds: nil)
        }
        playSessionLastTickWallTime = Date()
        let engineStatusBefore = engine.status
        engine.resume()
        // A song that is still being opened starts by itself as soon as it is ready.
        let started = (engine.status == .playing || engine.status == .loading)
        isPlaying = started
        playbackStatus = engine.status
        if started {
            albumSessionController.handleResumed()
            resumeSleepTimerCountdownIfNeeded()
        }
        if engine.status == engineStatusBefore {
            updateSystemNowPlaying(includeArtwork: false, reloadWidget: true)
        }
    }

    /// After the last song Next would stop the music, so the pages offer it only while a song follows.
    var hasSongToSkipTo: Bool {
        currentQueueIndex + 1 < queue.count || (repeatMode == .all && !queue.isEmpty)
    }

    public func nextTrack() async {
        guard !hasPrivateAudition && !engine.isPrivateAuditionActive else { return }
        guard !queue.isEmpty else { return }
        if albumSessionController.isSessionActive, let cur = currentTrack {
            albumSessionController.handleTrackSkipped(cur.id)
        }
        saveResumePosition()
        finalizePlaySessionDurationIfNeeded()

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
        guard !hasPrivateAudition && !engine.isPrivateAuditionActive else { return }
        guard !queue.isEmpty else { return }
        // Configurable restart threshold (default 3.0 s; user selectable 2s / 3s / 5s)
        if currentTime > previousTrackRestartThresholdSeconds {
            seek(to: 0.0)
            return
        }

        saveResumePosition()
        finalizePlaySessionDurationIfNeeded()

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

    /// Jumps to the first track of the next distinct album in the active queue (Poweramp-style album skip).
    public func nextAlbum() async {
        guard let index = nextAlbumIndex else { return }
        await playQueueIndex(index)
    }

    /// Where the next album in the queue begins, or nil when none follows.
    var nextAlbumIndex: Int? {
        guard queue.indices.contains(currentQueueIndex) else { return nil }
        let currentKey = AlbumGrouper.canonicalAlbumKey(for: queue[currentQueueIndex])
        let isOther: (Int) -> Bool = { AlbumGrouper.canonicalAlbumKey(for: self.queue[$0]) != currentKey }
        if let following = ((currentQueueIndex + 1)..<queue.count).first(where: isOther) { return following }
        return repeatMode == .all ? (0..<currentQueueIndex).first(where: isOther) : nil
    }

    /// Jumps to the start of the current album (if partway through) or the first track of the preceding album in the queue.
    public func previousAlbum() async {
        guard !queue.isEmpty, queue.indices.contains(currentQueueIndex) else { return }
        let currentKey = AlbumGrouper.canonicalAlbumKey(for: queue[currentQueueIndex])
        var currentAlbumStart = currentQueueIndex
        while currentAlbumStart > 0,
              AlbumGrouper.canonicalAlbumKey(for: queue[currentAlbumStart - 1]) == currentKey {
            currentAlbumStart -= 1
        }
        if currentQueueIndex > currentAlbumStart || currentTime > previousTrackRestartThresholdSeconds {
            if currentQueueIndex == currentAlbumStart {
                seek(to: 0.0)
            } else {
                await playQueueIndex(currentAlbumStart)
            }
            return
        }
        if currentAlbumStart > 0 {
            let prevAlbumKey = AlbumGrouper.canonicalAlbumKey(for: queue[currentAlbumStart - 1])
            var prevAlbumStart = currentAlbumStart - 1
            while prevAlbumStart > 0,
                  AlbumGrouper.canonicalAlbumKey(for: queue[prevAlbumStart - 1]) == prevAlbumKey {
                prevAlbumStart -= 1
            }
            await playQueueIndex(prevAlbumStart)
        } else if repeatMode == .all {
            let lastAlbumKey = AlbumGrouper.canonicalAlbumKey(for: queue[queue.count - 1])
            var lastAlbumStart = queue.count - 1
            while lastAlbumStart > 0,
                  AlbumGrouper.canonicalAlbumKey(for: queue[lastAlbumStart - 1]) == lastAlbumKey {
                lastAlbumStart -= 1
            }
            await playQueueIndex(lastAlbumStart)
        } else {
            seek(to: 0.0)
        }
    }

    public func seek(to seconds: Double) {
        guard !hasPrivateAudition && !engine.isPrivateAuditionActive else { return }
        guard currentTrack != nil else { return }
        let clamped = max(0.0, min(duration > 0 ? duration : seconds, seconds))
        // Record listening up to seek point so seeking forward cannot inflate play duration
        recordListeningWallClockTick()
        currentTime = clamped
        engine.seek(to: clamped)
        if clamped == 0, let currentTrack {
            writeResumePosition(trackID: currentTrack.id, seconds: nil)
        }
        persistImplicitSession()
        if enableSystemIntegration {
            nowPlayingController.updatePlaybackProgress(
                elapsedSeconds: clamped,
                status: playbackStatus,
                playbackRate: playbackRate
            )
            syncLiveActivity()
        }
    }

    public func stopPlayback() {
        playbackGeneration += 1
        stopEarMatchPreview()
        checkpointSession()
        recordListeningWallClockTick()
        flushPendingHearingDoseIfNeeded(force: true)
        if albumSessionController.isSessionActive {
            _ = albumSessionController.endSessionSynchronouslyAndPersist(playback: self)
        }
        engine.lockedPrivateAuditionSampleRateHz = nil
        stopAfterCurrentTrack = false
        let trackID = playSessionTrackID
        let playedAt = playSessionRecordedAt
        let accum = playSessionAccumulatedSeconds
        if let trackID, let playedAt, playSessionHasRecordedPlay, let database {
            enqueuePlayWrite {
                try? await database.updateLatestPlayDuration(trackID: trackID, playedAt: playedAt, durationPlayed: accum)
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

    /// Hides the compact mini-player bar without clearing the active playback queue.
    /// Automatically resets whenever playback starts, resumes, or advances to a new track.
    public func dismissMiniPlayer() {
        if isPlaying {
            pausePlayback()
        }
        isMiniPlayerDismissed = true
    }

    /// Restores visibility of the compact mini-player bar when a track is loaded.
    public func showMiniPlayer() {
        isMiniPlayerDismissed = false
    }

    /// Synchronously claims Ear-Match preview ownership before an async render starts,
    /// preventing `.onChange(of: activeEarMatchPreviewToken)` observers from cancelling an
    /// incoming probe when switching directly from another active probe.
    public func claimEarMatchPreviewToken(_ token: UUID) {
        let hadOtherActive = activeEarMatchPreviewToken != nil && activeEarMatchPreviewToken != token
        activeEarMatchPreviewToken = token
        if hadOtherActive {
            engine.stopEarMatchPreview()
        }
    }

    /// Starts an owned Ear-Match psychoacoustic probe preview and returns its ownership token.
    /// Cancels any previous probe and resets `activeEarMatchPreviewToken` automatically when stopped
    /// or when `engine.onPrivatePreviewCompleted` fires on natural completion.
    @discardableResult
    public func startEarMatchPreview(_ config: EarMatchProbeConfig, token: UUID = UUID()) async throws -> UUID {
        try Task.checkCancellation()
        if isPlaying {
            pausePlayback()
        }
        if liveRadio?.isOn == true { liveRadio?.answer(.pause) }
        let hadOtherActive = activeEarMatchPreviewToken != nil && activeEarMatchPreviewToken != token
        activeEarMatchPreviewToken = token
        if hadOtherActive {
            engine.stopEarMatchPreview()
        }
        do {
            try await engine.previewEarMatch(config)
            guard activeEarMatchPreviewToken == token, !Task.isCancelled else {
                if activeEarMatchPreviewToken == token {
                    engine.stopEarMatchPreview()
                    activeEarMatchPreviewToken = nil
                }
                throw CancellationError()
            }
            return token
        } catch {
            if activeEarMatchPreviewToken == token {
                engine.stopEarMatchPreview()
                activeEarMatchPreviewToken = nil
            }
            throw error
        }
    }

    /// Stops any active Ear-Match psychoacoustic probe preview.
    /// When `token` is provided, only stops if that token still owns the active preview.
    public func stopEarMatchPreview(token: UUID? = nil) {
        if let token, activeEarMatchPreviewToken != token {
            return
        }
        let hadActive = activeEarMatchPreviewToken != nil
        activeEarMatchPreviewToken = nil
        if hadActive || token == nil {
            engine.stopEarMatchPreview()
        }
    }

    // MARK: - Obedient Queue Editing (Strict User Order, Zero Auto-Insertion)

    public func enqueueNext(_ tracks: [Track]) {
        guard !tracks.isEmpty else { return }
        captureQueueUndoSnapshot(label: String(localized: "Play Next"), keepsPlayingSong: true)
        if queue.isEmpty {
            queue = tracks
            currentQueueIndex = 0
            showWaitingSong()
            persistImplicitSession()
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
        captureQueueUndoSnapshot(label: String(localized: "Add to Queue"), keepsPlayingSong: true)
        appendToQueue(tracks)
    }

    private func appendToQueue(_ tracks: [Track]) {
        let wasAtLastTrack = (currentQueueIndex == queue.count - 1)
        if let last = originalPositions?.max() {
            originalPositions?.append(contentsOf: (last + 1)...(last + tracks.count))
        }
        queue.append(contentsOf: tracks)
        if queue.count == tracks.count {
            currentQueueIndex = 0
            showWaitingSong()
        } else if wasAtLastTrack {
            refreshPreloadedNextTrack()
        }
        persistActiveSavedQueueSnapshotAsync()
    }

    /// The next song of an album that comes from a server. On a slow connection the one before can be over by then. The music
    /// goes on with this song, and Play would otherwise begin with the old one again.
    /// Nobody asked for it to be added, so it is no step of its own for Undo: it stood before the change that Undo was
    /// meant for. The steps since the album began have it too, or Undo would lose it. `album` are its songs that came
    /// before, and `last` the one that came last.
    func enqueueArrived(_ track: Track, after album: Set<UUID>, last: UUID?) async {
        let end = heardToTheEnd
        let goesOn = end?.generation == playbackGeneration && end?.request == musicRequests
            && playbackStatus == .stopped && currentTime == 0 && currentQueueIndex == queue.count - 1
            && !hasPrivateAudition && !engine.isPrivateAuditionActive && activeEarMatchPreviewToken == nil && liveRadio?.isOn != true
            && !engine.isInterrupted
        func add(to step: inout QueueUndoSnapshot) {
            // The queue before can be the same album, started at another song.
            guard !step.trackIDs.contains(track.id) else { return }
            step.trackIDs.append(track.id)
            if let end = step.originalPositions?.max() { step.originalPositions?.append(end + 1) }
        }
        for step in undoStack.indices where undoStack[step].trackIDs.contains(where: { album.contains($0) }) {
            add(to: &undoStack[step])
        }
        for step in redoStack.indices where redoStack[step].trackIDs.contains(where: { $0 == last }) {
            add(to: &redoStack[step])
        }
        appendToQueue([track])
        guard goesOn, let end else { return }
        currentQueueIndex += 1
        // Nobody expects music after a long silence, or on the speaker once the headphones are gone. The song waits for Play.
        let isExpected = Date().timeIntervalSince(end.at) < 120 && engine.currentRouteName == end.output
            && !(enableSystemIntegration && AVAudioSession.sharedInstance().isOtherAudioPlaying)
        await startPlayingCurrentQueueIndex(startAtSeconds: 0.0, startPaused: !isExpected)
    }

    /// The first song of an empty queue waits in the player. Without it nothing would show that there is a queue now.
    private func showWaitingSong() {
        guard currentTrack == nil, !hasPrivateAudition, let first = queue.first else { return }
        isMiniPlayerDismissed = false
        currentTrack = first
        isCurrentTrackLoved = first.isLoved
        currentTime = 0.0
        duration = first.effectiveDurationSeconds
        playbackStatus = .stopped
        loadArtworkAndLyricsAsync(for: first)
        updateSystemNowPlaying(includeArtwork: false, reloadWidget: true)
    }

    public func moveQueueItem(from source: IndexSet, to destination: Int) {
        guard !source.isEmpty, let last = source.last, last < queue.count,
              (0...queue.count).contains(destination) else { return }
        captureQueueUndoSnapshot(label: String(localized: "Reorder Queue"), keepsPlayingSong: true)
        let previousNextID = nextTrackCandidate()?.id
        let previousIndex = currentQueueIndex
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
        noteIndexShift(from: previousIndex)
        originalPositions?.move(fromOffsets: source, toOffset: destination)
        queue.move(fromOffsets: source, toOffset: destination)

        if nextTrackCandidate()?.id != previousNextID {
            refreshPreloadedNextTrack()
        }
        persistActiveSavedQueueSnapshotAsync()
    }

    /// The songs that the last "Clear Upcoming" took away.
    private(set) var clearedIDs: Set<UUID> = []

    public func clearUpcoming() {
        let first = currentQueueIndex + 1
        guard first < queue.count else { return }
        clearedIDs = Set(queue[first...].map(\.id))
        captureQueueUndoSnapshot(
            label: String(localized: "Clear Upcoming"), leaving: Array(queue[first...]),
            offersToast: true, keepsPlayingSong: true
        )
        removeQueueItems(at: IndexSet(integersIn: first..<queue.count))
    }

    public func removeQueueItem(at offsets: IndexSet) {
        guard let last = offsets.last, last < queue.count else { return }
        let label = offsets.count == 1 ? String(localized: "Remove Song") : String(localized: "Remove \(offsets.count) Songs")
        captureQueueUndoSnapshot(
            label: label, leaving: offsets.map { queue[$0] },
            offersToast: true, keepsPlayingSong: !offsets.contains(currentQueueIndex)
        )
        let previousIndex = currentQueueIndex
        removeQueueItems(at: offsets)
        noteIndexShift(from: previousIndex)
    }

    private func removeQueueItems(at offsets: IndexSet) {
        let removingCurrent = offsets.contains(currentQueueIndex)
        let removedBeforeCurrent = offsets.filter { $0 < currentQueueIndex }.count
        let previousNextID = nextTrackCandidate()?.id

        originalPositions?.remove(atOffsets: offsets)
        queue.remove(atOffsets: offsets)
        if queue.count < 2 {
            originalPositions = nil
            isShuffleEnabled = false
            shuffleMode = .off
        }

        if queue.isEmpty {
            resetQueue()
            return
        }

        if removingCurrent {
            // The song after the removed one goes on. After the last one the queue is at its end, as when a song ends there.
            let followingIndex = currentQueueIndex - removedBeforeCurrent
            let hasFollowing = queue.indices.contains(followingIndex)
            currentQueueIndex = hasFollowing ? followingIndex : (repeatMode == .all ? 0 : queue.count - 1)
            saveResumePosition()
            schedulePlayback(at: 0, playing: isPlaying && (hasFollowing || repeatMode == .all))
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
        // These songs are gone from the library. Undo in the queue must not bring back rows that cannot play.
        undoStack = Self.steps(undoStack, without: ids)
        redoStack = Self.steps(redoStack, without: ids)
        queueUndoDescription = undoStack.last?.label
        queueRedoDescription = redoStack.last?.label
        let offsets = IndexSet(queue.indices.filter { ids.contains(queue[$0].id) })
        if !offsets.isEmpty {
            removeQueueItems(at: offsets)
        } else if let current = currentTrack, ids.contains(current.id) {
            resetQueue()
        }
    }

    public func clearQueue() {
        if !queue.isEmpty {
            captureQueueUndoSnapshot(label: String(localized: "Clear Queue"), leaving: queue, offersToast: true)
            storeSavedQueuePlaceBeforeLeaving()
        }
        resetQueue()
    }

    // MARK: - Wave L2 Harmonic Flow & Wave L3 Album Session Coordination

    public func currentAlbumSessionPlaybackState() -> AlbumSessionPlaybackState {
        AlbumSessionPlaybackState(
            shuffleEnabled: isShuffleEnabled,
            crossfadeEnabled: crossfadeEnabled,
            skipSilenceEnabled: transitionSettings.skipSilenceEnabled,
            repeatMode: repeatMode.rawValue
        )
    }

    public func applyAlbumSessionPlaybackState(
        _ state: AlbumSessionPlaybackState,
        shuffleModeOverride: ShuffleMode? = nil
    ) {
        isShuffleEnabled = state.shuffleEnabled
        if state.shuffleEnabled {
            let resolved = shuffleModeOverride ?? .tracks
            shuffleMode = resolved == .off ? .tracks : resolved
        } else {
            shuffleMode = .off
            originalPositions = nil
        }
        // The session switched both off. One that is on again at its end was turned on in Settings meanwhile, and stays.
        let hasEnded = !albumSessionController.isSessionActive
        crossfadeEnabled = state.crossfadeEnabled || (hasEnded && crossfadeEnabled)
        let skipSilence = state.skipSilenceEnabled || (hasEnded && transitionSettings.skipSilenceEnabled)
        if transitionSettings.skipSilenceEnabled != skipSilence {
            transitionSettings.skipSilenceEnabled = skipSilence
        }
        repeatMode = RepeatMode(rawValue: state.repeatMode) ?? .off
        if !albumSessionController.isSessionActive {
            userDefaults.removeObject(forKey: DefaultsKey.settingsBeforeAlbumSession)
        }
        refreshPreloadedNextTrack()
        updateSystemNowPlaying(includeArtwork: false, reloadWidget: false)
    }

    /// Plays ordered album tracks inside an active Album Session without cancelling session tracking.
    public func playForAlbumSession(tracks: [Track], sourceLabel: String) async {
        guard !tracks.isEmpty else { return }
        beginMusicRequest()
        isMiniPlayerDismissed = false
        stopEarMatchPreview()
        leavePrivateAudition()
        if engine.isEngineLoopArmed || engine.practiceDrive != .unity { await restorePractice() }
        finalizePlaySessionDurationIfNeeded()
        storeSavedQueuePlaceBeforeLeaving()

        if !queue.isEmpty {
            captureQueueUndoSnapshot(label: String(localized: "Album Session"), leaving: queue)
        } else {
            redoStack.removeAll()
            queueRedoDescription = nil
        }
        // Without a queue before it, Undo leads to the change that emptied it, and that ends the session as well.
        if let last = undoStack.indices.last { undoStack[last].startsAlbumSession = true }
        // Only now: the saved queue and Undo have noted the order, shuffle and repeat of the queue that is left.
        persistCodable(currentAlbumSessionPlaybackState(), forKey: DefaultsKey.settingsBeforeAlbumSession)
        applyAlbumSessionPlaybackState(.sessionLocked)
        saveResumePosition()
        queueSourceLabel = sourceLabel
        savedQueueSwitchGeneration += 1
        activeSavedQueueID = nil
        isShuffleEnabled = false
        shuffleMode = .off
        originalPositions = nil
        queue = tracks
        currentQueueIndex = 0
        lastPlaybackError = nil

        await startPlayingCurrentQueueIndex(startAtSeconds: 0, startPaused: false)
    }

    public func refreshSystemOutputsForSessionChange() {
        updateSystemNowPlaying(includeArtwork: false, reloadWidget: true)
    }

    /// Replaces the upcoming portion of the queue (`currentQueueIndex + 1 ...`) in one atomic, undoable step
    /// for Wave L2 "Arrange by Flow".
    public func reorderUpcomingTracks(_ orderedUpcoming: [Track], undoLabel: String = String(localized: "Arrange by Flow")) {
        let upcomingStart = currentQueueIndex + 1
        guard upcomingStart < queue.count, !orderedUpcoming.isEmpty else { return }
        let staying = Set(orderedUpcoming.map(\.id))
        captureQueueUndoSnapshot(
            label: undoLabel, leaving: queue[upcomingStart...].filter { !staying.contains($0.id) }, keepsPlayingSong: true
        )
        let prefix = Array(queue.prefix(upcomingStart))
        queue = prefix + orderedUpcoming
        originalPositions = nil
        isShuffleEnabled = false
        shuffleMode = .off
        refreshPreloadedNextTrack()
        persistActiveSavedQueueSnapshotAsync()
    }

    /// Arranges the upcoming queue (`currentQueueIndex + 1 ...`) by Harmonic Flow off `@MainActor`,
    /// hydrating stored `track_harmonic_analysis` and `sonic_features.energy` from SQLite and
    /// preserving duplicate track occurrences cleanly via `HarmonicFlowPlan.orderedIndices`.
    @discardableResult
    public func arrangeUpcomingByFlow(
        shape: HarmonicFlowShape,
        database overrideDatabase: LibraryDatabase? = nil,
        seed: UInt64 = HarmonicFlowPlanner.defaultSeed
    ) async -> Bool {
        guard !queue.isEmpty else { return false }
        let currentIdx = max(0, min(queue.count - 1, currentQueueIndex))
        let upcomingStart = currentIdx + 1
        guard upcomingStart + 1 < queue.count else { return false }

        flowArrangeGeneration &+= 1
        let generation = flowArrangeGeneration

        let anchor = queue[currentIdx]
        let upcomingTracks = Array(queue[upcomingStart...])
        let planningTracks = [anchor] + upcomingTracks
        let planningTrackIDs = planningTracks.map(\.id)

        let db = overrideDatabase ?? self.database
        var analyses: [UUID: TrackHarmonicAnalysis] = [:]
        var energies: [UUID: Double] = [:]
        if let db {
            if let fetchedAnalyses = try? await db.fetchHarmonicAnalyses(trackIDs: planningTrackIDs) {
                analyses = fetchedAnalyses
            }
            if let fetchedEnergies = try? await db.fetchSonicEnergies(trackIDs: planningTrackIDs) {
                energies = fetchedEnergies
            }
        }
        guard !Task.isCancelled, generation == flowArrangeGeneration else { return false }

        let profiles: [HarmonicTrackProfile] = planningTracks.map { track in
            HarmonicTrackProfile(track: track, analysis: analyses[track.id], energy: energies[track.id] ?? 0.5)
        }

        let anchorID = anchor.id
        let plan = await Task.detached(priority: .userInitiated) {
            HarmonicFlowPlanner.plan(
                profiles: profiles,
                startingWith: anchorID,
                shape: shape,
                seed: seed
            )
        }.value

        guard !Task.isCancelled, generation == flowArrangeGeneration else { return false }

        let latestIdx = max(0, min(queue.count - 1, currentQueueIndex))
        guard latestIdx == currentIdx,
              latestIdx + 1 < queue.count,
              Array(queue[latestIdx...]).map(\.id) == planningTrackIDs else {
            return false
        }

        let orderedUpcoming = Self.reorderedUpcomingTracks(
            planningTracks: planningTracks,
            orderedIndices: plan.orderedIndices
        )
        reorderUpcomingTracks(orderedUpcoming, undoLabel: String(localized: "Arrange by Flow (\(shape.displayName))"))
        return true
    }

    /// Maps `HarmonicFlowPlan.orderedIndices` back to exact upcoming `Track` occurrences,
    /// skipping index `0` (the currently playing anchor) and preserving every duplicate occurrence.
    public nonisolated static func reorderedUpcomingTracks(
        planningTracks: [Track],
        orderedIndices: [Int]
    ) -> [Track] {
        guard planningTracks.count > 1 else { return [] }
        var orderedUpcoming: [Track] = []
        orderedUpcoming.reserveCapacity(planningTracks.count - 1)
        var seenIndices = Set<Int>()
        for idx in orderedIndices {
            guard idx > 0, idx < planningTracks.count, seenIndices.insert(idx).inserted else {
                continue
            }
            orderedUpcoming.append(planningTracks[idx])
        }
        if orderedUpcoming.count < planningTracks.count - 1 {
            for idx in 1..<planningTracks.count where !seenIndices.contains(idx) {
                orderedUpcoming.append(planningTracks[idx])
            }
        }
        return orderedUpcoming
    }

    // MARK: - Private Audition Context Snapshot & Restore (Edition Compare / Blind ABX)

    /// Captures the listener's current playback context (if not already captured by an outer audition)
    /// and returns a session token that restores the prior track, position, and queue once all
    /// private audition sessions dismiss.
    @discardableResult
    public func beginPrivateAudition(lockedSampleRateHz: Double? = nil) -> UUID {
        // Like the song, a radio station pauses and waits for the user to bring it back.
        if liveRadio?.isOn == true { liveRadio?.answer(.pause) }
        if let lockedSampleRateHz, lockedSampleRateHz >= 8_000.0 {
            engine.lockedPrivateAuditionSampleRateHz = lockedSampleRateHz
        }
        // An explicit legacy ABX/compare takes over the existing outer snapshot.
        if privateListen.isActive {
            let token = UUID()
            activeAuditionTokens.insert(token)
            privateListen.cancel()
            updateSystemNowPlaying(includeArtwork: false, reloadWidget: true)
            return token
        }
        if activeAuditionSnapshot == nil {
            finalizePlaySessionDurationIfNeeded()
            pauseSleepTimerCountdownIfNeeded()
            if albumSessionController.isSessionActive {
                albumSessionController.handlePaused()
            }
            activeAuditionShuffleMode = shuffleMode
            activeAuditionSnapshot = MobilePlaybackAuditionSnapshot(
                track: currentTrack,
                positionSeconds: currentTime,
                wasPlaying: isPlaying,
                queue: queue,
                currentQueueIndex: currentQueueIndex,
                queueSourceLabel: queueSourceLabel,
                activeSavedQueueID: activeSavedQueueID,
                isShuffleEnabled: isShuffleEnabled,
                originalPositions: originalPositions,
                repeatMode: repeatMode
            )
            if isPlaying {
                engine.pause()
                isPlaying = false
                playbackStatus = currentTrack == nil ? .stopped : .paused
            }
        }
        let token = UUID()
        activeAuditionTokens.insert(token)
        updateSystemNowPlaying(includeArtwork: false, reloadWidget: true)
        return token
    }

    /// Stops any active private audition stream and resets audition gain trim back to unity (`0.0 dB`)
    /// without discarding the outer session snapshot.
    public func stopPrivateAuditionAudio() {
        if engine.isPrivateAuditionActive {
            engine.stop()
        } else if abs(engine.auditionGainTrimDb) > 0.0001 {
            engine.setAuditionGainTrimDb(0.0)
        }
    }

    /// Ends a private audition session token and restores the captured playback context once the
    /// final active audition session closes.
    public func endPrivateAudition(token: UUID) async {
        guard let snapshot = popPrivateAuditionSnapshotIfLast(token: token) else { return }
        await restoreFromAuditionSnapshot(snapshot)
    }

    /// Synchronous teardown entry point for SwiftUI `onDisappear` / `Done` actions.
    public func scheduleEndPrivateAudition(token: UUID) {
        guard let snapshot = popPrivateAuditionSnapshotIfLast(token: token) else { return }
        Task { @MainActor [weak self] in
            await self?.restoreFromAuditionSnapshot(snapshot)
        }
    }

    private func popPrivateAuditionSnapshotIfLast(token: UUID) -> MobilePlaybackAuditionSnapshot? {
        guard activeAuditionTokens.remove(token) != nil else { return nil }
        stopPrivateAuditionAudio()
        guard activeAuditionTokens.isEmpty, let snapshot = activeAuditionSnapshot else { return nil }
        activeAuditionSnapshot = nil
        engine.lockedPrivateAuditionSampleRateHz = nil
        return snapshot
    }

    private func restoreFromAuditionSnapshot(_ snapshot: MobilePlaybackAuditionSnapshot) async {
        let bounds = (abLoopStartSeconds, abLoopEndSeconds)
        let savedShuffleMode = activeAuditionShuffleMode
        activeAuditionShuffleMode = .off
        defer {
            if currentTrack?.id == snapshot.track?.id {
                abLoopStartSeconds = bounds.0
                abLoopEndSeconds = bounds.1
            }
            syncEngineDSPStagesToTelemetry()
        }
        engine.stop()
        // The same songs can have new hearts, plays or tags, given while the preview was open. Those of the snapshot are older.
        if queue.map(\.id) != snapshot.queue.map(\.id) {
            keepSongsForUndo(notIn: snapshot.queue)
            queue = snapshot.queue
        }
        queueSourceLabel = snapshot.queueSourceLabel
        activeSavedQueueID = snapshot.activeSavedQueueID
        isShuffleEnabled = snapshot.isShuffleEnabled
        shuffleMode = snapshot.isShuffleEnabled ? (savedShuffleMode == .albums ? .albums : .tracks) : .off
        originalPositions = snapshot.originalPositions
        repeatMode = snapshot.repeatMode

        guard !snapshot.queue.isEmpty else {
            currentQueueIndex = 0
            currentTrack = snapshot.track
            currentTime = snapshot.positionSeconds
            duration = snapshot.track?.effectiveDurationSeconds ?? 0
            isPlaying = false
            playbackStatus = .stopped
            updateSystemNowPlaying(includeArtwork: false, reloadWidget: true)
            return
        }

        let safeIndex = max(0, min(snapshot.queue.count - 1, snapshot.currentQueueIndex))
        currentQueueIndex = safeIndex
        let restoredTrack = snapshot.track ?? snapshot.queue[safeIndex]
        let limit = restoredTrack.effectiveDurationSeconds
        let restoredPosition = max(0.0, limit > 0 ? min(limit, snapshot.positionSeconds) : snapshot.positionSeconds)

        let resolution = resolvePlayableTrack(queue[safeIndex], queueIndex: safeIndex)
        if resolution.existsOnDisk {
            let heard = (id: playSessionTrackID, seconds: playSessionAccumulatedSeconds, isCounted: playSessionHasRecordedPlay,
                         countedAt: playSessionRecordedAt, isSent: hasScrobbledCurrentPlay, unsent: scrobbleBaseline)
            await startPlayingCurrentQueueIndex(
                startAtSeconds: restoredPosition,
                startPaused: true
            )
            // The song goes on where it was. Counted anew, one play of it became two, here and on Last.fm.
            if let id = heard.id, id == playSessionTrackID, playSessionAccumulatedSeconds == 0 {
                playSessionAccumulatedSeconds = heard.seconds
                playSessionHasRecordedPlay = heard.isCounted
                playSessionRecordedAt = heard.countedAt
                hasScrobbledCurrentPlay = heard.isSent
                scrobbleBaseline = heard.unsent
            }
            if albumSessionController.isSessionActive {
                albumSessionController.handlePaused()
            }
        } else {
            currentTrack = restoredTrack
            isCurrentTrackLoved = restoredTrack.isLoved
            currentTime = restoredPosition
            duration = restoredTrack.effectiveDurationSeconds
            isPlaying = false
            playbackStatus = .paused
            persistImplicitSession()
            updateSystemNowPlaying(includeArtwork: false, reloadWidget: true)
        }
    }

    private func resetQueue() {
        if albumSessionController.isSessionActive {
            _ = albumSessionController.endSessionSynchronouslyAndPersist(playback: self)
        }
        saveResumePosition()
        implicitSessionPersistWorkItem?.cancel()
        implicitSessionPersistWorkItem = nil
        let defaults = userDefaults
        let key = DefaultsKey.implicitSession
        let fileURL = sessionStorageURL
        MobilePlaybackPersistenceQueue.queue.async {
            defaults.removeObject(forKey: key)
            if let fileURL {
                try? FileManager.default.removeItem(at: fileURL)
            }
        }
        queueSourceLabel = nil
        savedQueueSwitchGeneration += 1
        persistSavedQueueTask?.cancel()
        persistSavedQueueTask = nil
        assetLoadTask?.cancel()
        lyricsLoadTask?.cancel()
        loadedArtworkHash = nil
        lastLoadedLyricsTrackID = nil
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
        shuffleMode = .off
        stopAfterCurrentTrack = false
        queue = []
        currentQueueIndex = 0
        currentTrack = nil
        duration = 0
        clearABLoop()
        currentTrackBookmarks = []
        currentTrackPracticeLoops = []
        activeSavedQueueID = nil
        isMiniPlayerDismissed = false
        stopPlayback()
    }

    // MARK: - Musicolet-Style Saved Queues (Persisted in SQLite `saved_queues`)

    public func clearQueueError() { queueError = nil }

    public func refreshSavedQueues() async {
        guard let database else { return }
        do {
            let previousWidgetQueue = savedQueues.first { $0.id == activeSavedQueueID } ?? savedQueues.first
            savedQueues = try await database.fetchSavedQueues()
            if let id = activeSavedQueueID, !savedQueues.contains(where: { $0.id == id }) {
                activeSavedQueueID = nil
                queueSourceLabel = nil
                persistImplicitSession()
            }
            let widgetQueue = savedQueues.first { $0.id == activeSavedQueueID } ?? savedQueues.first
            publishControlQueuesToSharedGroup()
            if previousWidgetQueue?.id != widgetQueue?.id || previousWidgetQueue?.name != widgetQueue?.name {
                updateSystemNowPlaying(includeArtwork: false, reloadWidget: true)
            }
        } catch {
            queueError = String(localized: "Couldn’t load saved queues. Try again.")
        }
    }

    public func saveCurrentQueue(named name: String) async {
        guard !queue.isEmpty else { return }
        queueError = nil
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let finalName = trimmed.isEmpty ? String(localized: "Saved Queue") : trimmed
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
                queueError = String(localized: "Couldn’t save this queue. Your current queue is unchanged.")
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
            shuffleMode: shuffleMode,
            forSavedQueueID: snapshot.id
        )
        if snapshot.trackIDs == queue.map(\.id) {
            storeSavedQueuePlaceBeforeLeaving()
            activeSavedQueueID = snapshot.id
            queueSourceLabel = snapshot.name
            persistImplicitSession()
            updateSystemNowPlaying(includeArtwork: false, reloadWidget: true)
        }
    }

    /// A widget or CarPlay resume is an explicit play request, even if the app was paused.
    public func resumeSavedQueue(_ id: UUID) async {
        beginMusicRequest()
        queueError = nil
        if activeSavedQueueID == id, currentTrack != nil {
            await refreshSavedQueues()
            guard activeSavedQueueID == id else {
                queueError = String(localized: "This saved queue no longer exists.")
                return
            }
            guard queueError == nil else { return }
            if engine.status == .stopped {
                await startPlayingCurrentQueueIndex(startAtSeconds: currentTime, startPaused: false)
            } else if !isPlaying {
                resumePlayback()
            }
        } else {
            await switchToSavedQueue(id, preservePauseState: false)
        }
    }

    public func switchToSavedQueue(_ id: UUID) async {
        await switchToSavedQueue(id, preservePauseState: true)
    }

    /// Switches to a persisted saved queue while preserving its shuffle, repeat, original order,
    /// and (when `preservePauseState` is true) keeping playback paused if the user was already paused (H11).
    public func switchToSavedQueue(_ id: UUID, preservePauseState: Bool) async {
        beginMusicRequest()
        // Counted before waiting for the library: what the listener starts meanwhile wins.
        savedQueueSwitchGeneration += 1
        let generation = savedQueueSwitchGeneration
        await savedQueueWriteTask?.value
        await destinationUndoTask?.value
        guard generation == savedQueueSwitchGeneration else { return }
        let wasPaused = (playbackStatus == .paused)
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
                queueError = String(localized: "This saved queue no longer exists.")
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
                queueError = String(localized: "Couldn't load this queue. Try again.")
            }
            return
        }
        guard !resolvedTracks.isEmpty, !saved.trackIDs.isEmpty else {
            queueError = String(localized: "None of the songs in this queue are in your library.")
            return
        }
        leavePrivateAudition()
        finalizePlaySessionDurationIfNeeded()
        guard generation == savedQueueSwitchGeneration else { return }
        let available = Set(resolvedTracks.map(\.id))
        let savedIndex = min(max(0, saved.currentIndex), saved.trackIDs.count - 1)
        let preceding = saved.trackIDs.prefix(savedIndex).filter { available.contains($0) }.count
        let restoredPosition = available.contains(saved.trackIDs[savedIndex])
            ? max(0.0, saved.currentPositionSeconds) : 0

        if albumSessionController.isSessionActive {
            _ = await albumSessionController.endSession(playback: self)
            guard generation == savedQueueSwitchGeneration else { return }
        }
        captureQueueUndoSnapshot(label: String(localized: "Switch Queue"), leaving: songsLeaving(for: resolvedTracks))
        saveResumePosition()
        queueSourceLabel = saved.name
        let restoredSession = sessionState(forSavedQueue: saved.id)
        activeSavedQueueID = saved.id
        isShuffleEnabled = restoredSession.isShuffleEnabled && resolvedTracks.count > 1
        if isShuffleEnabled {
            let storedMode = savedQueueShuffleModes[saved.id.uuidString]
            shuffleMode = (storedMode == .albums) ? .albums : .tracks
        } else {
            shuffleMode = .off
        }
        if isShuffleEnabled, let positions = restoredSession.originalPositions,
           positions.count == saved.trackIDs.count {
            originalPositions = saved.trackIDs.indices.compactMap {
                available.contains(saved.trackIDs[$0]) ? positions[$0] : nil
            }
        } else {
            originalPositions = isShuffleEnabled ? Array(resolvedTracks.indices) : nil
        }
        queue = resolvedTracks
        currentQueueIndex = min(preceding, resolvedTracks.count - 1)
        currentTime = restoredPosition
        repeatMode = restoredSession.repeatMode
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
        await destinationUndoTask?.value
        guard let saved = savedQueues.first(where: { $0.id == id }) else { return [] }
        let requested = Array(saved.trackIDs.prefix(max(1, limit)))
        if let database {
            return (try? await database.fetchTracks(ids: requested, includeBlobs: false)) ?? []
        }
        return Array((inMemorySavedTracks[id] ?? []).prefix(max(1, limit)))
    }

    /// Appends a track to another saved queue without interrupting current playback.
    public func copyTrack(_ track: Track, toSavedQueue queueID: UUID) async {
        await savedQueueWriteTask?.value
        await destinationUndoTask?.value
        queueError = nil
        guard var target = savedQueues.first(where: { $0.id == queueID }) else {
            queueError = String(localized: "This saved queue no longer exists.")
            return
        }
        if let database {
            do {
                guard let updated = try await database.appendQueueOccurrence(track.id, to: queueID, expected: target.trackIDs) else {
                    queueError = String(localized: "The destination queue changed. Please try again.")
                    await refreshSavedQueues()
                    return
                }
                if let index = savedQueues.firstIndex(where: { $0.id == queueID }) { savedQueues[index] = updated }
            } catch {
                queueError = String(localized: "Couldn't add song to \"\(target.name)\".")
            }
        } else if let idx = savedQueues.firstIndex(where: { $0.id == queueID }) {
            target.trackIDs.append(track.id)
            target.updatedAt = Date()
            savedQueues[idx] = target
            inMemorySavedTracks[queueID, default: []].append(track)
        }
    }

    /// Moves a song from the active queue into another saved queue (with Undo/Redo support).
    public func moveQueueTrack(at index: Int, toSavedQueue queueID: UUID) async {
        guard queue.indices.contains(index), queueID != activeSavedQueueID,
              let destination = savedQueues.first(where: { $0.id == queueID }) else { return }
        let track = queue[index]
        let snapshot = queueSnapshot(
            label: String(localized: "Move Song"), leaving: [track], destination: (destination, track),
            keepsPlayingSong: index != currentQueueIndex
        )
        await copyTrack(track, toSavedQueue: queueID)
        guard queueError == nil else { return }
        guard queue.map(\.id) == snapshot.trackIDs, activeSavedQueueID == snapshot.activeSavedQueueID else {
            undoDestinationAppend(destination, trackID: track.id)
            return
        }
        pushUndo(snapshot, offersToast: true)
        // The music may have gone on to the next song while the library was asked.
        let previousIndex = currentQueueIndex
        removeQueueItems(at: IndexSet(integer: index))
        noteIndexShift(from: previousIndex)
    }

    private func undoDestinationAppend(_ destination: SavedQueue, trackID: UUID) {
        // Remove only the occurrence we appended. Preserve later renames, additions and playback progress.
        guard let index = savedQueues.firstIndex(where: { $0.id == destination.id }),
              savedQueues[index].trackIDs.starts(with: destination.trackIDs + [trackID]) else {
            queueError = String(localized: "The destination queue changed. Its songs were left intact.")
            return
        }
        let occurrence = destination.trackIDs.count
        savedQueues[index].trackIDs.remove(at: occurrence)
        if database == nil, var cached = inMemorySavedTracks[destination.id], cached.indices.contains(occurrence) {
            cached.remove(at: occurrence)
            inMemorySavedTracks[destination.id] = cached
        }
        guard let database else { return }
        let previous = destinationUndoTask
        destinationUndoTask = Task { @MainActor in
            await previous?.value
            do {
                if try await database.removeAppendedOccurrence(trackID, from: destination) == false {
                    self.queueError = String(localized: "The destination queue changed. Its songs were left intact.")
                }
            } catch {
                self.queueError = String(localized: "Couldn’t undo the change to the destination queue.")
            }
            await self.refreshSavedQueues()
        }
    }

    private func redoDestinationAppend(_ destination: SavedQueue, track: Track) {
        guard let index = savedQueues.firstIndex(where: { $0.id == destination.id }),
              savedQueues[index].trackIDs == destination.trackIDs else {
            queueError = String(localized: "The destination queue changed. Its songs were left intact.")
            return
        }
        savedQueues[index].trackIDs.append(track.id)
        if database == nil {
            inMemorySavedTracks[destination.id, default: []].append(track)
        }
        guard let database else { return }
        let previous = destinationUndoTask
        destinationUndoTask = Task { @MainActor in
            await previous?.value
            do {
                if try await database.appendQueueOccurrence(track.id, to: destination.id, expected: destination.trackIDs) == nil {
                    self.queueError = String(localized: "The destination queue changed. Its songs were left intact.")
                }
            } catch {
                self.queueError = String(localized: "Couldn’t redo the change to the destination queue.")
            }
            await self.refreshSavedQueues()
        }
    }

    public func undoLastQueueMutation() {
        guard let snap = undoStack.popLast() else { return }
        let staying = Set(snap.trackIDs)
        var redoSnap = queueSnapshot(
            label: snap.label, leaving: queue.filter { !staying.contains($0.id) },
            destination: snap.destination, keepsPlayingSong: snap.keepsPlayingSong
        )
        redoSnap.indexShift = -snap.indexShift
        if redoStack.count == 15 { redoStack.removeFirst() }
        redoStack.append(redoSnap)
        queueUndoDescription = undoStack.last?.label
        queueRedoDescription = redoStack.last?.label
        if let destination = snap.destination {
            undoDestinationAppend(destination.queue, trackID: destination.track.id)
        }
        applyQueueSnapshot(snap)
    }

    public func redoLastQueueMutation() {
        guard let snap = redoStack.popLast() else { return }
        let staying = Set(snap.trackIDs)
        var undoSnap = queueSnapshot(
            label: snap.label, leaving: queue.filter { !staying.contains($0.id) },
            destination: snap.destination, keepsPlayingSong: snap.keepsPlayingSong
        )
        undoSnap.indexShift = -snap.indexShift
        if undoStack.count == 15 { undoStack.removeFirst() }
        undoStack.append(undoSnap)
        queueUndoDescription = undoStack.last?.label
        queueRedoDescription = redoStack.last?.label
        if let destination = snap.destination {
            redoDestinationAppend(destination.queue, track: destination.track)
        }
        applyQueueSnapshot(snap)
    }

    private func applyQueueSnapshot(_ snap: QueueUndoSnapshot) {
        if snap.startsAlbumSession, albumSessionController.isSessionActive {
            _ = albumSessionController.endSessionSynchronouslyAndPersist(playback: self)
        }
        // Hearts, ratings and play counts given since the change stay: the queue's own songs come first.
        // Only places are looked up: a table of the songs themselves takes 170 MB for 50,000 of them.
        let staying = queue
        var places: [UUID: Int] = [:]
        places.reserveCapacity(staying.count + snap.leaving.count)
        for (place, song) in staying.enumerated() where places[song.id] == nil { places[song.id] = place }
        for (place, song) in snap.leaving.enumerated() where places[song.id] == nil {
            places[song.id] = staying.count + place
        }
        let restored = snap.trackIDs.compactMap { id -> Track? in
            guard let place = places[id] else { return nil }
            return place < staying.count ? staying[place] : snap.leaving[place - staying.count]
        }
        guard !restored.isEmpty else {
            resetQueue()
            return
        }
        if snap.activeSavedQueueID != activeSavedQueueID { storeSavedQueuePlaceBeforeLeaving() }
        savedQueueSwitchGeneration += 1
        let keptIndex: Int? = snap.keepsPlayingSong ? currentTrack.flatMap { playing in
            Self.occurrence(of: playing.id, in: snap.trackIDs, nearest: currentQueueIndex - snap.indexShift)
        } : nil
        if keptIndex == nil { saveResumePosition() }
        queue = restored
        currentQueueIndex = keptIndex ?? max(0, min(restored.count - 1, snap.currentQueueIndex))
        isShuffleEnabled = snap.isShuffleEnabled
        shuffleMode = snap.isShuffleEnabled ? (snap.shuffleMode == .off ? .tracks : snap.shuffleMode) : .off
        originalPositions = snap.originalPositions
        let saved = savedQueues.first { $0.id == snap.activeSavedQueueID }
        activeSavedQueueID = saved?.id
        queueSourceLabel = snap.activeSavedQueueID == nil ? snap.queueSourceLabel : saved?.name
        if keptIndex != nil {
            refreshPreloadedNextTrack()
            updateSystemNowPlaying(includeArtwork: false, reloadWidget: true)
            persistActiveSavedQueueSnapshotAsync()
            return
        }
        currentTime = snap.elapsedSeconds
        repeatMode = snap.repeatMode
        // The song that plays leaves the queue with this change. Paused music stays paused all the same.
        let playing = snap.keepsPlayingSong ? isPlaying : snap.wasPlaying
        if currentTrack?.id == queue[currentQueueIndex].id, isPlaying == playing,
           engine.status == .playing || engine.status == .paused {
            playbackGeneration += 1
            seek(to: snap.elapsedSeconds)
            refreshPreloadedNextTrack()
            updateSystemNowPlaying(includeArtwork: false, reloadWidget: true)
        } else {
            schedulePlayback(at: snap.elapsedSeconds, playing: playing)
        }
        persistActiveSavedQueueSnapshotAsync()
    }

    /// Where a song stands in a queue. Of several copies it is the one closest to the expected place.
    static func occurrence(of id: UUID, in queue: [UUID], nearest expected: Int) -> Int? {
        queue.indices.filter { queue[$0] == id }.min { abs($0 - expected) < abs($1 - expected) }
    }

    private func schedulePlayback(at elapsed: Double, playing: Bool) {
        playbackGeneration += 1
        let generation = playbackGeneration
        finalizePlaySessionDurationIfNeeded()
        engine.stop()
        currentTrack = queue[currentQueueIndex]
        currentTime = elapsed
        duration = currentTrack?.effectiveDurationSeconds ?? 0
        isPlaying = playing
        playbackStatus = playing ? .playing : .paused
        Task { @MainActor in
            guard generation == self.playbackGeneration else { return }
            await self.startPlayingCurrentQueueIndex(startAtSeconds: elapsed, startPaused: !playing)
        }
    }

    /// `leaving`: the songs that the change takes out of the queue. The step brings them back.
    private func captureQueueUndoSnapshot(
        label: String, leaving: [Track] = [], offersToast: Bool = false, keepsPlayingSong: Bool = false
    ) {
        pushUndo(queueSnapshot(label: label, leaving: leaving, keepsPlayingSong: keepsPlayingSong), offersToast: offersToast)
    }

    /// Leaves out the steps with songs that were deleted. What such a step would have brought back goes to the step
    /// before it, which counted on it.
    private static func steps(_ stack: [QueueUndoSnapshot], without deleted: Set<UUID>) -> [QueueUndoSnapshot] {
        var kept: [QueueUndoSnapshot] = []
        var handedOn: [Track] = []
        for step in stack.reversed() {
            let bringsBack = handedOn + step.leaving
            if step.trackIDs.contains(where: { deleted.contains($0) }) {
                handedOn = bringsBack.filter { !deleted.contains($0.id) }
            } else {
                var next = step
                next.leaving = bringsBack
                kept.append(next)
                handedOn = []
            }
        }
        return kept.reversed()
    }

    /// The queue is about to be exchanged without a step of its own. Its songs stay within reach of Undo and Redo.
    private func keepSongsForUndo(notIn next: [Track]) {
        guard canUndoQueueMutation || canRedoQueueMutation else { return }
        let staying = Set(next.map(\.id))
        let leaving = queue.filter { !staying.contains($0.id) }
        guard !leaving.isEmpty else { return }
        if let last = undoStack.indices.last { undoStack[last].leaving = leaving + undoStack[last].leaving }
        if let last = redoStack.indices.last { redoStack[last].leaving = leaving + redoStack[last].leaving }
    }

    /// The songs of the queue that are not in the one that takes its place. Whoever taps one song after the other in a
    /// list of 50,000 plays the same songs each time, and every step kept a copy of all of them: about 65 MB.
    private func songsLeaving(for next: [Track]) -> [Track] {
        let staying = Set(next.map(\.id))
        let count = queue.reduce(0) { $0 + (staying.contains($1.id) ? 0 : 1) }
        // Most of them leave: the old queue as it is needs no second copy.
        if count * 2 > queue.count { return queue }
        return count == 0 ? [] : queue.filter { !staying.contains($0.id) }
    }

    private func noteIndexShift(from previousIndex: Int) {
        guard !undoStack.isEmpty else { return }
        undoStack[undoStack.count - 1].indexShift = currentQueueIndex - previousIndex
    }

    private func queueSnapshot(
        label: String,
        leaving: [Track],
        destination: (queue: SavedQueue, track: Track)? = nil,
        keepsPlayingSong: Bool = false
    ) -> QueueUndoSnapshot {
        QueueUndoSnapshot(
            label: label, trackIDs: queue.map(\.id), leaving: leaving, currentQueueIndex: currentQueueIndex,
            elapsedSeconds: currentTime, wasPlaying: isPlaying, repeatMode: repeatMode,
            queueSourceLabel: queueSourceLabel, destination: destination,
            isShuffleEnabled: isShuffleEnabled, shuffleMode: shuffleMode, originalPositions: originalPositions,
            activeSavedQueueID: activeSavedQueueID, keepsPlayingSong: keepsPlayingSong
        )
    }

    private func pushUndo(_ snapshot: QueueUndoSnapshot, offersToast: Bool) {
        queueUndoOffersToast = offersToast
        if undoStack.count == 15 { undoStack.removeFirst() }
        undoStack.append(snapshot)
        // The oldest steps go first when they hold too many songs. The newest one always stays.
        var kept = undoStack.reduce(0) { $0 + $1.leaving.count }
        while undoStack.count > 1, kept > Self.mostSongsKeptForUndo {
            kept -= undoStack.removeFirst().leaving.count
        }
        queueUndoDescription = snapshot.label
        queueUndoRevision &+= 1
        redoStack.removeAll()
        queueRedoDescription = nil
    }

    private func saveSessionState(
        _ state: SavedQueueSessionState,
        shuffleMode: ShuffleMode,
        forSavedQueueID id: UUID
    ) {
        savedQueueSessionStates[id.uuidString] = state
        persistCodable(savedQueueSessionStates, forKey: DefaultsKey.savedQueueSessionStates)
        savedQueueShuffleModes[id.uuidString] = state.isShuffleEnabled ? shuffleMode : .off
        persistCodable(savedQueueShuffleModes, forKey: DefaultsKey.savedQueueShuffleModes)
    }

    public func renameSavedQueue(_ id: UUID, to newName: String) async {
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        queueError = nil
        if let database {
            do {
                let renamed = try await database.renameSavedQueue(id: id, to: trimmed)
                if !renamed {
                    queueError = String(localized: "This saved queue no longer exists.")
                }
                await refreshSavedQueues()
            } catch {
                queueError = String(localized: "Couldn’t rename this queue. Try again.")
            }
        } else if let index = savedQueues.firstIndex(where: { $0.id == id }) {
            savedQueues[index].name = trimmed
            savedQueues[index].updatedAt = Date()
        }
        if activeSavedQueueID == id, queueError == nil {
            queueSourceLabel = trimmed
            persistImplicitSession()
        }
        updateSystemNowPlaying(includeArtwork: false, reloadWidget: true)
    }

    public func deleteSavedQueue(_ id: UUID) async {
        queueError = nil
        if activeSavedQueueID == id {
            persistSavedQueueTask?.cancel()
            persistSavedQueueTask = nil
        }
        do {
            try await database?.deleteSavedQueue(id: id)
            try? await database?.upsertSidecarTombstone(SidecarTombstone(
                entityKind: SidecarMergeEngine.EntityKind.savedQueue,
                entityID: id.uuidString,
                deletedAt: Date()
            ))
        } catch {
            queueError = String(localized: "Couldn't delete this saved queue. Try again.")
            return
        }
        if activeSavedQueueID == id {
            persistSavedQueueTask?.cancel()
            persistSavedQueueTask = nil
            activeSavedQueueID = nil
            queueSourceLabel = nil
            persistImplicitSession()
        }
        savedQueues.removeAll { $0.id == id }
        inMemorySavedTracks[id] = nil
        updateSystemNowPlaying(includeArtwork: false, reloadWidget: true)
        savedQueueSessionStates.removeValue(forKey: id.uuidString)
        persistCodable(savedQueueSessionStates, forKey: DefaultsKey.savedQueueSessionStates)
        savedQueueShuffleModes.removeValue(forKey: id.uuidString)
        persistCodable(savedQueueShuffleModes, forKey: DefaultsKey.savedQueueShuffleModes)
    }

    // MARK: - Per-Route & Per-Device EQ Helpers (with Compare A/B & Undo)

    public var activeEQSettings: EQSettings {
        perRouteEQ.settings(for: telemetry.outputRouteKind, deviceName: telemetry.outputRouteName)
    }

    public func hasDeviceEQOverride(for deviceName: String?) -> Bool {
        perRouteEQ.hasDeviceOverride(for: deviceName)
    }

    public func canUndoEQChange(for route: AudioOutputRouteKind, deviceName: String? = nil) -> Bool {
        let effectiveDevice = deviceName.flatMap { perRouteEQ.hasDeviceOverride(for: $0) ? $0 : nil }
        let key = Self.eqUndoScopeKey(route: route, deviceName: effectiveDevice)
        return !(eqUndoHistoryByScope[key]?.isEmpty ?? true)
    }

    public func setUseDeviceEQOverride(
        _ enabled: Bool,
        forDeviceName deviceName: String,
        fallbackRoute: AudioOutputRouteKind
    ) {
        let targetScopeKey = Self.eqUndoScopeKey(
            route: fallbackRoute,
            deviceName: enabled ? deviceName : nil
        )
        recordEQUndoSnapshot(
            route: fallbackRoute,
            deviceName: deviceName,
            scopeKey: targetScopeKey
        )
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
        let usesOverride = deviceName.map { perRouteEQ.hasDeviceOverride(for: $0) } ?? false
        let effectiveDevice = usesOverride ? deviceName : nil
        recordEQUndoSnapshot(
            route: route,
            deviceName: effectiveDevice,
            scopeKey: Self.eqUndoScopeKey(route: route, deviceName: effectiveDevice)
        )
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
        let usesOverride = deviceName.map { perRouteEQ.hasDeviceOverride(for: $0) } ?? false
        let effectiveDevice = usesOverride ? deviceName : nil
        recordEQUndoSnapshot(
            route: route,
            deviceName: effectiveDevice,
            scopeKey: Self.eqUndoScopeKey(route: route, deviceName: effectiveDevice)
        )
        var updated = perRouteEQ
        if let deviceName, updated.hasDeviceOverride(for: deviceName) {
            updated.setSettings(.flat, forDeviceName: deviceName)
        } else {
            updated.reset(for: route)
        }
        perRouteEQ = updated
    }

    public func undoLastEQChange(for route: AudioOutputRouteKind, deviceName: String? = nil) {
        let usesOverride = deviceName.map { perRouteEQ.hasDeviceOverride(for: $0) } ?? false
        let effectiveDevice = usesOverride ? deviceName : nil
        let key = Self.eqUndoScopeKey(route: route, deviceName: effectiveDevice)
        guard var stack = eqUndoHistoryByScope[key], let snap = stack.popLast() else { return }
        eqUndoHistoryByScope[key] = stack.isEmpty ? nil : stack
        var updated = perRouteEQ
        // A headphone with a sound of its own leaves the one of the route alone, and so does its Undo. Others may have
        // changed that in between.
        if effectiveDevice == nil { updated.setSettings(snap.routeSettings, for: snap.route) }
        if let devName = snap.deviceName {
            if let devSettings = snap.deviceOverrideSettings {
                updated.setSettings(devSettings, forDeviceName: devName)
            } else {
                updated.removeDeviceOverride(forDeviceName: devName)
            }
        }
        perRouteEQ = updated
    }

    public func undoLastEQChange() {
        undoLastEQChange(for: telemetry.outputRouteKind, deviceName: telemetry.outputRouteName)
    }

    /// The preset of one's own that saving under this name would replace.
    func customEQPreset(named name: String) -> EQPreset? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let finalName = trimmed.isEmpty ? String(localized: "Custom Preset") : trimmed
        return customEQPresets.first { $0.name.localizedCaseInsensitiveCompare(finalName) == .orderedSame }
    }

    @discardableResult
    public func saveCustomEQPreset(name: String, from settings: EQSettings) -> EQPreset {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let finalName = trimmed.isEmpty ? String(localized: "Custom Preset") : trimmed
        let preset = EQPreset(
            id: "user-\(UUID().uuidString)",
            name: finalName,
            preampDb: settings.preampDb,
            graphicGainsDb: settings.graphicGainsDb,
            parametricBands: settings.parametricBands
        )
        customEQPresets.removeAll { $0.name.localizedCaseInsensitiveCompare(finalName) == .orderedSame }
        customEQPresets.append(preset)
        return preset
    }

    /// Many files are simply called "ParametricEQ". The second one gets a name of its own and does not take the place
    /// of a preset that is already there. The same file again changes nothing.
    @discardableResult
    func saveImportedEQPreset(name: String, from settings: EQSettings) -> EQPreset {
        func sounds(_ bands: [EQBand]) -> [EQBand] {
            let anyID = settings.parametricBands.first?.id ?? UUID()
            return bands.map { band in
                var plain = band
                plain.id = anyID
                return plain
            }
        }
        let wanted = sounds(settings.parametricBands)
        var free = name
        var number = 2
        while let taken = customEQPreset(named: free) {
            let isTheSame = taken.preampDb == settings.preampDb
                && taken.graphicGainsDb == settings.graphicGainsDb
                && sounds(taken.parametricBands) == wanted
            if isTheSame { return taken }
            free = "\(name) \(number)"
            number += 1
        }
        return saveCustomEQPreset(name: free, from: settings)
    }

    public func deleteCustomEQPreset(id: String) {
        customEQPresets.removeAll { $0.id == id }
    }

    public func resetClippingCounter() {
        engine.resetClippingCounter()
        clippingMetrics = .zero
    }

    public func refreshClippingMetrics() {
        engine.refreshClippingMetrics()
        clippingMetrics = engine.clippingMetrics
    }

    /// Applies the clipping detector's suggested attenuation upstream in `StereoMatrix`
    /// (before `clippingDetector.observeStereo`) rather than post-detector output trim,
    /// and resets the latched clipping counter.
    @discardableResult
    public func applySuggestedHeadroomAttenuation(overrideMetrics: ClippingMetrics? = nil) -> Double {
        let metrics: ClippingMetrics
        if let overrideMetrics {
            metrics = overrideMetrics
        } else {
            refreshClippingMetrics()
            metrics = clippingMetrics
        }
        let attenuation = metrics.suggestedAttenuationDb
        guard attenuation < -0.05 else {
            resetClippingCounter()
            return stereoMatrixSettings.isEnabled ? stereoMatrixSettings.headroomDb : 0.0
        }
        let updated: StereoMatrixSettings
        if !stereoMatrixSettings.isEnabled {
            let clampedSuggested = max(-12.0, min(0.0, (attenuation * 10.0).rounded() / 10.0))
            updated = StereoMatrixSettings(isEnabled: true, headroomDb: clampedSuggested)
        } else {
            var next = stereoMatrixSettings
            let combined = max(-12.0, min(0.0, ((next.headroomDb + attenuation) * 10.0).rounded() / 10.0))
            next.headroomDb = combined
            updated = next
        }
        stereoMatrixSettings = updated
        resetClippingCounter()
        return updated.headroomDb
    }

    public func setBluetoothAutoResume(_ enabled: Bool, forDeviceName name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        var updated = bluetoothAutoResumeDeviceNames
        if enabled {
            updated.insert(trimmed)
        } else {
            updated.remove(trimmed)
        }
        bluetoothAutoResumeDeviceNames = updated
    }

    public func isBluetoothAutoResumeEnabled(forDeviceName name: String) -> Bool {
        bluetoothAutoResumeDeviceNames.contains(name.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    public func refreshTodayHearingDose() async {
        guard let database else { return }
        let resetGen = hearingDoseResetGeneration
        let key = HearingDoseMath.dayKey(for: Date())
        let record = try? await database.fetchHearingDoseDaily(dayKey: key)
        guard hearingDoseResetGeneration == resetGen else { return }
        if let record {
            todayHearingDose = record
        } else if pendingHearingDoseSeconds <= 0.1 || todayHearingDose?.dayKey != key {
            todayHearingDose = nil
        }
    }

    /// Single-owner manual exposure logger routed through `MobilePlaybackController` so UI views
    /// never compete with the controller's automatic exposure accumulator.
    @discardableResult
    public func recordManualHearingDoseExposure(
        seconds: Double,
        atSPLdB: Double? = nil,
        now: Date = Date()
    ) async throws -> HearingDoseDailyRecord {
        let clampedSeconds = max(0.0, seconds)
        let spl = max(30.0, min(115.0, atSPLdB ?? estimatedCurrentSPLdB()))
        let resetGen = hearingDoseResetGeneration
        if let database {
            let previous = hearingDoseFlushTask
            var result: Result<HearingDoseDailyRecord, Error>?
            let task = Task { @MainActor [weak self, database] in
                await previous?.value
                guard let self, self.hearingDoseResetGeneration == resetGen else { return }
                do {
                    let updated = try await database.recordHearingDoseExposure(
                        addSeconds: clampedSeconds,
                        atSPLdB: spl,
                        now: now
                    )
                    try? await database.deleteSidecarTombstone(
                        entityKind: SidecarMergeEngine.EntityKind.hearingDose,
                        entityID: updated.dayKey
                    )
                    if self.hearingDoseResetGeneration == resetGen {
                        self.todayHearingDose = updated
                    }
                    result = .success(updated)
                } catch {
                    result = .failure(error)
                }
            }
            hearingDoseFlushTask = task
            await task.value
            if let result {
                return try result.get()
            }
            return HearingDoseDailyRecord(dayKey: HearingDoseMath.dayKey(for: now))
        }
        guard hearingDoseResetGeneration == resetGen else {
            return HearingDoseDailyRecord(dayKey: HearingDoseMath.dayKey(for: now))
        }
        let todayKey = HearingDoseMath.dayKey(for: now)
        let baseline = (todayHearingDose?.dayKey == todayKey) ? todayHearingDose : nil
        let updated = HearingDoseMath.accumulate(
            existing: baseline,
            addSeconds: clampedSeconds,
            atSPLdB: spl,
            now: now
        )
        todayHearingDose = updated
        return updated
    }

    /// Clears today's accumulated hearing dose both in memory (including unflushed pending slices)
    /// and in SQLite so no stale flush can resurrect reset exposure.
    public func resetTodayHearingDose(now: Date = Date()) async throws {
        hearingDoseResetGeneration &+= 1
        let inFlight = hearingDoseFlushTask
        hearingDoseFlushTask = nil
        pendingHearingDoseSeconds = 0.0
        pendingHearingDoseSPLWeightedSeconds = 0.0
        lastHearingDoseFlushDate = now
        await inFlight?.value
        if let database {
            let key = HearingDoseMath.dayKey(for: now)
            try await database.deleteHearingDoseDaily(dayKey: key)
            try? await database.upsertSidecarTombstone(SidecarTombstone(
                entityKind: SidecarMergeEngine.EntityKind.hearingDose,
                entityID: key,
                deletedAt: now
            ))
        }
        todayHearingDose = nil
    }

    public func fetchRecentHearingDoseHistory(limit: Int = 7) async -> [HearingDoseDailyRecord] {
        guard let database else {
            return todayHearingDose.map { [$0] } ?? []
        }
        return (try? await database.fetchHearingDoseDailyHistory(limit: limit)) ?? []
    }

    private static func eqUndoScopeKey(route: AudioOutputRouteKind, deviceName: String?) -> String {
        if let trimmed = deviceName?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty {
            return "dev::\(route.rawValue)::\(trimmed)"
        }
        return "route::\(route.rawValue)"
    }

    private func recordEQUndoSnapshot(
        route: AudioOutputRouteKind,
        deviceName: String?,
        scopeKey: String
    ) {
        let snap = EQScopedUndoSnapshot(
            route: route,
            deviceName: deviceName,
            routeSettings: perRouteEQ.settings(for: route),
            deviceOverrideSettings: deviceName.flatMap {
                perRouteEQ.hasDeviceOverride(for: $0) ? perRouteEQ.settings(for: route, deviceName: $0) : nil
            }
        )
        var stack = eqUndoHistoryByScope[scopeKey] ?? []
        if stack.last != snap {
            stack.append(snap)
            if stack.count > 24 {
                stack.removeFirst(stack.count - 24)
            }
            eqUndoHistoryByScope[scopeKey] = stack
        }
    }

    // MARK: - Convolution Impulse Response Loader

    /// Reading and converting a long room response can take a second, which the first page must not wait for.
    /// The first song waits for it, see `startPlayingCurrentQueueIndex`.
    private func loadStoredImpulseResponse() {
        guard let storedPath = convolutionSettings.impulseFilePath,
              let url = Self.resolveImpulseURL(for: storedPath),
              FileManager.default.fileExists(atPath: url.path) else { return }
        let convolution = engine.convolutionEngine
        convolution.updateSampleRate(engine.configuredSampleRateHz)
        storedImpulseTask = Task { @MainActor [weak self] in
            while true {
                let normalizes = self?.convolutionSettings.autoNormalizeGain
                let info = await Task.detached(priority: .userInitiated) { () -> LoadedImpulseInfo? in
                    try? convolution.loadImpulseFile(at: url)
                }.value
                guard let self else { return }
                guard self.convolutionSettings.impulseFilePath == storedPath else {
                    // Removed by the listener meanwhile. A new file is loaded only after this, see below.
                    self.engine.clearImpulseResponse()
                    break
                }
                guard let info else { break }
                if abs(info.targetSampleRate - self.engine.configuredSampleRateHz) > 1
                    || normalizes != self.convolutionSettings.autoNormalizeGain {
                    // Made for another output or another setting than the present one.
                    convolution.updateSampleRate(self.engine.configuredSampleRateHz)
                    continue
                }
                self.loadedImpulseInfo = info
                self.engine.applyConvolutionSettings(self.convolutionSettings)
                self.syncEngineDSPStagesToTelemetry()
                break
            }
            self?.storedImpulseTask = nil
        }
    }

    private func waitForStoredImpulse() async {
        let deadline = ContinuousClock.now.advanced(by: storedImpulseWaitLimit)
        while storedImpulseTask != nil, ContinuousClock.now < deadline {
            do { try await Task.sleep(for: .milliseconds(10)) } catch { return }
        }
    }

    public func loadImpulseResponse(from url: URL) async throws {
        // Two files at once would leave it to chance which of them is heard.
        await storedImpulseTask?.value
        let accessed = url.startAccessingSecurityScopedResource()
        defer { if accessed { url.stopAccessingSecurityScopedResource() } }

        // Copy into app-owned ImpulseResponses folder so reloads survive sandbox restarts.
        let irDir = MobileAppGroup.containerURL.appendingPathComponent("ImpulseResponses", isDirectory: true)
        let safeName = url.lastPathComponent.isEmpty ? "impulse.wav" : url.lastPathComponent
        let destURL = irDir.appendingPathComponent(safeName)
        // Copying and converting a long room response takes a while, so neither may hold up the page.
        let convolution = engine.convolutionEngine
        convolution.updateSampleRate(engine.configuredSampleRateHz)
        var info = try await Task.detached(priority: .userInitiated) { () -> LoadedImpulseInfo in
            let files = FileManager.default
            try files.createDirectory(at: irDir, withIntermediateDirectories: true)
            if url.standardizedFileURL != destURL.standardizedFileURL {
                let fresh = irDir.appendingPathComponent("\(UUID().uuidString)-\(safeName)")
                defer { try? files.removeItem(at: fresh) }
                try files.copyItem(at: url, to: fresh)
                if files.fileExists(atPath: destURL.path) {
                    _ = try files.replaceItemAt(destURL, withItemAt: fresh)
                } else {
                    try files.moveItem(at: fresh, to: destURL)
                }
            }
            return try convolution.loadImpulseFile(at: destURL)
        }.value
        if abs(info.targetSampleRate - engine.configuredSampleRateHz) > 1 {
            // Music with another sample rate started meanwhile.
            info = try engine.loadImpulseResponse(at: destURL)
        }
        loadedImpulseInfo = info
        var updated = convolutionSettings
        updated.isEnabled = true
        // Store container-relative path so iOS sandbox container UUID changes never break saved IRs.
        updated.impulseFilePath = "ImpulseResponses/\(safeName)"
        updated.impulseDisplayName = info.displayName
        updated.sourceSampleRateHz = Int(clamped: info.originalSampleRate.rounded())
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

    /// False when that place is not after A. B then stays as it was.
    @discardableResult
    public func setABLoopEnd(at seconds: Double? = nil) -> Bool {
        let point = max(0.0, seconds ?? currentTime)
        if abLoopStartSeconds == nil {
            abLoopStartSeconds = 0.0
        }
        guard let start = abLoopStartSeconds, point > start + 0.25 else { return false }
        abLoopEndSeconds = point
        if currentTime >= point {
            seek(to: start)
        }
        return true
    }

    public func clearABLoop() {
        abLoopStartSeconds = nil
        abLoopEndSeconds = nil
    }

    // MARK: - Named Practice Loops & ±0.25s Precision Nudging (100% Free)

    private var effectivePracticeLoopDuration: Double? {
        let d = max(duration, currentTrack?.effectiveDurationSeconds ?? 0)
        return (d.isFinite && d > 0) ? d : nil
    }

    public var canNudgeLoopABackward: Bool {
        guard let a = abLoopStartSeconds else { return false }
        if let b = abLoopEndSeconds {
            return TrackPracticeLoop.nudgedStart(
                currentStart: a,
                currentEnd: b,
                delta: -TrackPracticeLoop.nudgeStepSeconds,
                trackDuration: effectivePracticeLoopDuration
            ) != nil
        }
        return ((a - TrackPracticeLoop.nudgeStepSeconds) * 100.0).rounded() / 100.0 >= 0
    }

    public var canNudgeLoopAForward: Bool {
        guard let a = abLoopStartSeconds else { return false }
        if let b = abLoopEndSeconds {
            return TrackPracticeLoop.nudgedStart(
                currentStart: a,
                currentEnd: b,
                delta: TrackPracticeLoop.nudgeStepSeconds,
                trackDuration: effectivePracticeLoopDuration
            ) != nil
        }
        let candidate = ((a + TrackPracticeLoop.nudgeStepSeconds) * 100.0).rounded() / 100.0
        if let dur = effectivePracticeLoopDuration {
            return candidate < dur - TrackPracticeLoop.minimumLoopDurationSeconds
        }
        return candidate.isFinite
    }

    public var canNudgeLoopBBackward: Bool {
        guard let a = abLoopStartSeconds, let b = abLoopEndSeconds else { return false }
        return TrackPracticeLoop.nudgedEnd(
            currentStart: a,
            currentEnd: b,
            delta: -TrackPracticeLoop.nudgeStepSeconds,
            trackDuration: effectivePracticeLoopDuration
        ) != nil
    }

    public var canNudgeLoopBForward: Bool {
        guard let a = abLoopStartSeconds, let b = abLoopEndSeconds else { return false }
        guard let nextB = TrackPracticeLoop.nudgedEnd(
            currentStart: a,
            currentEnd: b,
            delta: TrackPracticeLoop.nudgeStepSeconds,
            trackDuration: effectivePracticeLoopDuration
        ) else {
            return false
        }
        return abs(nextB - b) >= 0.005
    }

    @discardableResult
    public func nudgeLoopA(by delta: Double) -> Double? {
        guard let a = abLoopStartSeconds, delta.isFinite, delta != 0 else { return nil }
        if let b = abLoopEndSeconds {
            guard let nextA = TrackPracticeLoop.nudgedStart(
                currentStart: a,
                currentEnd: b,
                delta: delta,
                trackDuration: effectivePracticeLoopDuration
            ) else {
                return nil
            }
            abLoopStartSeconds = nextA
            return nextA
        }
        let candidate = ((a + delta) * 100.0).rounded() / 100.0
        guard candidate.isFinite, candidate >= 0 else { return nil }
        if let dur = effectivePracticeLoopDuration, candidate >= dur - TrackPracticeLoop.minimumLoopDurationSeconds {
            return nil
        }
        abLoopStartSeconds = candidate
        return candidate
    }

    @discardableResult
    public func nudgeLoopB(by delta: Double) -> Double? {
        guard let a = abLoopStartSeconds, let b = abLoopEndSeconds, delta.isFinite, delta != 0 else { return nil }
        guard let nextB = TrackPracticeLoop.nudgedEnd(
            currentStart: a,
            currentEnd: b,
            delta: delta,
            trackDuration: effectivePracticeLoopDuration
        ), abs(nextB - b) >= 0.005 else {
            return nil
        }
        abLoopEndSeconds = nextB
        if currentTime >= nextB {
            seek(to: a)
        }
        return nextB
    }

    /// Sets both loop endpoints atomically and seeks immediately to A.
    public func applyPracticeLoop(_ loop: TrackPracticeLoop) {
        let dur = effectivePracticeLoopDuration
        guard TrackPracticeLoop.isValidRange(start: loop.startSeconds, end: loop.endSeconds, trackDuration: dur)
                || (dur == nil && loop.isValid(trackDuration: nil)) else {
            return
        }
        abLoopStartSeconds = loop.startSeconds
        abLoopEndSeconds = loop.endSeconds
        seek(to: loop.startSeconds)
        MobileHaptics.selectionConfirmed()
    }

    public func refreshPracticeLoopsForCurrentTrack() async {
        guard let track = currentTrack, let database else {
            currentTrackPracticeLoops = []
            return
        }
        let fetched = (try? await database.fetchPracticeLoops(
            forTrackID: track.id,
            trackPath: track.filePath,
            cueSheetPath: track.cueSheetPath,
            cueTrackNumber: track.cueTrackNumber
        )) ?? []
        if currentTrack?.id == track.id {
            currentTrackPracticeLoops = fetched
        }
    }

    public func nextDefaultPracticeLoopName() -> String {
        let existingLower = Set(currentTrackPracticeLoops.map { $0.name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() })
        var index = max(1, currentTrackPracticeLoops.count + 1)
        var candidate = TrackPracticeLoop.defaultName(existingCount: index - 1)
        while existingLower.contains(candidate.lowercased()) {
            index += 1
            candidate = TrackPracticeLoop.defaultName(existingCount: index - 1)
        }
        return candidate
    }

    @discardableResult
    public func saveCurrentPracticeLoop(name: String? = nil) async -> TrackPracticeLoop? {
        guard let track = currentTrack,
              let start = abLoopStartSeconds,
              let end = abLoopEndSeconds,
              TrackPracticeLoop.isValidRange(start: start, end: end, trackDuration: effectivePracticeLoopDuration) else {
            return nil
        }
        let trimmed = name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let resolvedName = trimmed.isEmpty ? nextDefaultPracticeLoopName() : trimmed
        let now = Date()
        let loop = TrackPracticeLoop(
            trackID: track.id,
            trackPath: track.filePath,
            cueSheetPath: track.cueSheetPath,
            cueTrackNumber: track.cueTrackNumber,
            name: resolvedName,
            startSeconds: start,
            endSeconds: end,
            createdAt: now,
            updatedAt: now
        )
        if let database {
            guard await keepsMark(isLoop: true, { try await database.upsertPracticeLoop(loop) }) else { return nil }
            await refreshPracticeLoopsForCurrentTrack()
        } else {
            currentTrackPracticeLoops.append(loop)
            currentTrackPracticeLoops.sort {
                if $0.startSeconds != $1.startSeconds { return $0.startSeconds < $1.startSeconds }
                return $0.createdAt < $1.createdAt
            }
        }
        MobileHaptics.selectionConfirmed()
        return loop
    }

    @discardableResult
    public func renamePracticeLoop(id: UUID, name: String) async -> Bool {
        guard let loop = currentTrackPracticeLoops.first(where: { $0.id == id }) else { return false }
        return await renamePracticeLoop(loop, name: name)
    }

    /// The song may have ended while the new name was typed. The loop is renamed all the same.
    @discardableResult
    func renamePracticeLoop(_ loop: TrackPracticeLoop, name: String) async -> Bool {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        var renamed = loop
        renamed.name = trimmed
        renamed.updatedAt = Date()
        if let database {
            let saved = renamed
            guard await keepsMark(isLoop: true, { try await database.upsertPracticeLoop(saved) }) else { return false }
            await refreshPracticeLoopsForCurrentTrack()
        } else if let index = currentTrackPracticeLoops.firstIndex(where: { $0.id == loop.id }) {
            currentTrackPracticeLoops[index] = renamed
        }
        return true
    }

    /// Runs one change of the bookmarks or loops, and says so when the library could not keep it.
    private func keepsMark(isLoop: Bool = false, _ change: () async throws -> Void) async -> Bool {
        do {
            try await change()
            if markProblem != nil { markProblem = nil }
            return true
        } catch {
            logger.error("A bookmark or loop was not saved: \(error.localizedDescription, privacy: .public)")
            markProblemIsAboutLoop = isLoop
            markProblem = String(localized: "Couldn’t save to the library.")
            return false
        }
    }

    public func deletePracticeLoop(id: UUID) async {
        let trackID = currentTrackPracticeLoops.first(where: { $0.id == id })?.trackID ?? currentTrack?.id
        if let database {
            guard await keepsMark(isLoop: true, { try await database.deletePracticeLoop(id: id) }) else { return }
            try? await database.upsertSidecarTombstone(SidecarTombstone(
                entityKind: SidecarMergeEngine.EntityKind.practiceLoop,
                entityID: id.uuidString,
                deletedAt: Date(),
                trackID: trackID
            ))
            await refreshPracticeLoopsForCurrentTrack()
        } else {
            currentTrackPracticeLoops.removeAll { $0.id == id }
        }
    }

    public func refreshBookmarksForCurrentTrack() async {
        if markProblem != nil { markProblem = nil } // it was about the song before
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
            : String(localized: "Bookmark at \(SleepTimerSheet.formatCountdown(pos))")
        let bookmark = TrackBookmark(
            trackID: track.id,
            trackPath: track.filePath,
            cueSheetPath: track.cueSheetPath,
            cueTrackNumber: track.cueTrackNumber,
            positionSeconds: pos,
            name: resolvedName
        )
        if let database {
            guard await keepsMark({ try await database.upsertBookmark(bookmark) }) else { return nil }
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
            guard await keepsMark({ try await database.deleteBookmark(id: bookmark.id) }) else { return }
            try? await database.upsertSidecarTombstone(SidecarTombstone(
                entityKind: SidecarMergeEngine.EntityKind.bookmark,
                entityID: bookmark.id.uuidString,
                deletedAt: Date(),
                trackID: bookmark.trackID
            ))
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

    /// New times were saved for a song. An offset from its old ones must not move them, also when another song plays now.
    func resetLyricsOffset(for trackID: UUID) {
        if currentTrack?.id == trackID {
            resetLyricsOffset()
        } else if persistedLyricsOffsets.removeValue(forKey: trackID.uuidString) != nil {
            persistCodable(persistedLyricsOffsets, forKey: DefaultsKey.lyricsOffsets)
        }
    }

    /// Checks whether a sidecar `.lrc` file can be written next to `track` (honoring security-scoped access).
    public func canWriteSyncedLRC(for track: Track) -> Bool {
        let lease = engine.securityScopedAccessResolver?(track.filePath)
        defer { lease?() }
        let trackURL = URL(fileURLWithPath: track.filePath)
        let directoryURL = trackURL.deletingLastPathComponent()
        let lrcURL = trackURL.deletingPathExtension().appendingPathExtension("lrc")
        let fm = FileManager.default
        guard fm.isWritableFile(atPath: directoryURL.path) else { return false }
        if fm.fileExists(atPath: lrcURL.path) {
            return fm.isWritableFile(atPath: lrcURL.path)
        }
        return true
    }

    /// Saves a tap-synced LRC sidecar next to the track and updates the live lyrics view immediately.
    public func saveSyncedLRC(_ lrcText: String, for track: Track) async throws {
        let lease = engine.securityScopedAccessResolver?(track.filePath)
        defer { lease?() }
        let trackURL = URL(fileURLWithPath: track.filePath)
        let lrcURL = trackURL.deletingPathExtension().appendingPathExtension("lrc")
        // The songs of a CUE album share one file. Beside it, the words of one would show with all the others.
        if track.cueSheetPath == nil, track.cueTrackNumber == nil {
            try lrcText.write(to: lrcURL, atomically: true, encoding: .utf8)
        }
        // The lyrics in the library go before the file, so the old times there must not come back.
        // Saved like an edit in the tag editor: without that mark the next sync took the Mac's old times for newer ones.
        if let database, let row = try await database.fetchTrack(id: track.id) {
            var edit = MobileTagEditDraft()
            edit.lyricsSyncedLRC = .set(lrcText)
            _ = try await database.commitMobileTagEdit(
                edit, cover: nil, releaseTypes: [row.id: row.albumReleaseType], to: [row.id], originDeviceID: "local", onProgress: { _ in }
            )
        }

        if currentTrack?.id == track.id {
            let parsed = LyricsManager.parseLRC(lrcText).lines
            currentLyrics = LyricsData(
                plainText: currentLyrics.plainText,
                syncedLRC: lrcText,
                source: String(localized: "sidecar .lrc")
            )
            parsedSyncedLyrics = parsed
        }
    }

    /// Applies a route change (automatically triggered by `AVAudioSession.routeChangeNotification`
    /// and directly callable from tests).
    public func handleRouteChange(
        kind: AudioOutputRouteKind,
        name: String,
        reason: AVAudioSession.RouteChangeReason? = nil
    ) {
        let previousKind = telemetry.outputRouteKind
        let previousName = telemetry.outputRouteName
        // Also during a blind test: equalizer and fine trim are stored and looked up under this device.
        telemetry.outputRouteKind = kind
        telemetry.outputRouteName = name
        if !hasPrivateAudition && !engine.isPrivateAuditionActive {
            telemetry.outputSampleRateHz = engine.configuredSampleRateHz
            telemetry.audioSessionSampleRateHz = engine.audioSessionReportedSampleRateHz
        }

        let restoredTrim = max(-24.0, min(0.0, Self.resolvedFineTrimDb(
            from: fineDigitalTrimByRoute,
            kind: kind,
            deviceName: name
        )))
        if abs(restoredTrim - fineDigitalTrimDb) > 0.001 {
            fineDigitalTrimDb = restoredTrim
        }
        applyActiveRouteEQToEngine()

        let routeChanged = (previousKind != kind) || (previousName != name)
        let isBluetoothOrCar = (kind == .bluetooth || kind == .airPods || kind == .carPlay)
        if reason != .oldDeviceUnavailable
            && !hasPrivateAudition
            && !engine.isPrivateAuditionActive
            && routeChanged && isBluetoothOrCar
            && isBluetoothAutoResumeEnabled(forDeviceName: name)
            && !engine.isInterrupted
            && !isPlaying
            && liveRadio?.player.systemStation == nil // Also while a station is paused: Play means the station then.
            && currentTrack != nil
            && playbackStatus == .paused {
            resumePlayback()
        }
    }

    // MARK: - Love, Rating & Repeat Mode

    /// Hearts and stars belong to songs in the library. For one from a music server a double tap on the cover, the Lock Screen
    /// or Siri showed a heart that was kept nowhere.
    private static func requireLibrarySong(_ track: Track, in database: LibraryDatabase) async throws {
        guard try await database.fetchTrack(id: track.id) == nil else { return }
        throw SonoKeepError.databaseError(track.filePath.contains("/OpenSubsonicCache/")
            ? String(localized: "This song plays from a server and is not in your library.") : "Track not found")
    }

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
                try await Self.requireLibrarySong(track, in: database)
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
                    fallback: String(localized: "Couldn't update loved status. Try again.")
                )
                MobileHaptics.error()
                updateSystemNowPlaying(includeArtwork: false, reloadWidget: true)
                return
            }
        }
        updateSystemNowPlaying(includeArtwork: false, reloadWidget: true)
    }

    public func setRatingForCurrentTrack(_ rating: Int) async {
        guard var track = currentTrack else { return }
        let clamped = max(0, min(100, rating))
        let previousRating = track.rating
        track.rating = clamped
        currentTrack = track
        for index in queue.indices where queue[index].id == track.id {
            queue[index].rating = clamped
        }
        if let database {
            do {
                try await Self.requireLibrarySong(track, in: database)
                try await database.setRating(trackID: track.id, rating: clamped)
            } catch {
                takeBackRating(clamped, previous: previousRating, of: track.id)
                lastPlaybackError = UserFacingErrorFormatter.format(
                    error,
                    fallback: String(localized: "Couldn't update the rating. Try again.")
                )
                MobileHaptics.error()
                return
            }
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

    /// Stars that could not be saved must not stay on the page. Newer ones, given meanwhile, stay.
    private func takeBackRating(_ rating: Int, previous: Int, of trackID: UUID) {
        if var current = currentTrack, current.id == trackID, current.rating == rating {
            current.rating = previous
            currentTrack = current
        }
        for index in queue.indices where queue[index].id == trackID && queue[index].rating == rating {
            queue[index].rating = previous
        }
    }

    public func cycleRepeatMode() {
        guard !albumSessionController.isSessionActive else { return } // locked, like shuffle
        switch repeatMode {
        case .off: repeatMode = .all
        case .all: repeatMode = .one
        case .one: repeatMode = .off
        }
        refreshPreloadedNextTrack()
    }

    /// Toggles obedient shuffle on the active queue without interrupting the currently playing track.
    public func toggleShuffle() {
        setShuffleMode(isShuffleEnabled ? .off : .tracks)
    }

    /// Cycles shuffle mode: Off → Tracks → Albums → Off.
    public func cycleShuffleMode() {
        switch shuffleMode {
        case .off: setShuffleMode(.tracks)
        case .tracks: setShuffleMode(.albums)
        case .albums: setShuffleMode(.off)
        }
    }

    /// Applies explicit `ShuffleMode` (`.off`, `.tracks`, `.albums`) while preserving exact unshuffle order.
    public func setShuffleMode(_ mode: ShuffleMode) {
        if mode != .off {
            guard !albumSessionController.isSessionActive else { return }
            guard queue.count > 1 else { return }
        }
        guard mode != shuffleMode else { return }

        if mode == .off {
            if let positions = originalPositions {
                let order = queue.indices.sorted { positions[$0] < positions[$1] }
                let playing = order.firstIndex(of: currentQueueIndex) ?? 0
                queue = order.map { queue[$0] }
                currentQueueIndex = playing
            }
            originalPositions = nil
            shuffleMode = .off
            isShuffleEnabled = false
            refreshPreloadedNextTrack()
            persistActiveSavedQueueSnapshotAsync()
            updateSystemNowPlaying(includeArtwork: false, reloadWidget: false)
            return
        }

        let positions = originalPositions ?? Array(queue.indices)
        let upcomingStart = min(queue.count, currentQueueIndex + 1)
        let prefixIndices = Array(0..<upcomingStart)
        let upcomingIndices = Array(upcomingStart..<queue.count)

        let reorderedUpcoming: [Int]
        switch mode {
        case .off:
            reorderedUpcoming = upcomingIndices
        case .tracks:
            reorderedUpcoming = upcomingIndices.shuffled()
        case .albums:
            // Preserve each album's internal track order (using original positions when transitioning from track shuffle)
            // and shuffle whole album blocks cleanly.
            let sortedByOriginal = upcomingIndices.sorted { positions[$0] < positions[$1] }
            var blocksByKey: [String: [Int]] = [:]
            var keyOrder: [String] = []
            for idx in sortedByOriginal {
                let key = AlbumGrouper.canonicalAlbumKey(for: queue[idx])
                if blocksByKey[key] == nil {
                    keyOrder.append(key)
                }
                blocksByKey[key, default: []].append(idx)
            }
            let currentKey = queue.indices.contains(currentQueueIndex)
                ? AlbumGrouper.canonicalAlbumKey(for: queue[currentQueueIndex])
                : nil
            var leadingBlock: [Int] = []
            var otherBlocks: [[Int]] = []
            for key in keyOrder {
                guard let block = blocksByKey[key] else { continue }
                if let currentKey, key == currentKey {
                    leadingBlock = block
                } else {
                    otherBlocks.append(block)
                }
            }
            otherBlocks.shuffle()
            reorderedUpcoming = leadingBlock + otherBlocks.flatMap { $0 }
        }

        let fullOrder = prefixIndices + reorderedUpcoming
        originalPositions = fullOrder.map { positions[$0] }
        queue = fullOrder.map { queue[$0] }
        shuffleMode = mode
        isShuffleEnabled = true
        refreshPreloadedNextTrack()
        persistActiveSavedQueueSnapshotAsync()
        updateSystemNowPlaying(includeArtwork: false, reloadWidget: false)
    }

    /// Keeps playback controller's in-memory track snapshots synchronized after library tag or love edits.
    public func syncUpdatedTrack(_ updated: Track) {
        syncUpdatedTracks([updated])
    }

    /// Looks through the queue once, however many songs changed.
    public func syncUpdatedTracks(_ songs: [Track]) {
        if let playingID = currentTrack?.id, let updated = songs.last(where: { $0.id == playingID }) {
            currentTrack = updated
            isCurrentTrackLoved = updated.isLoved
            if updated.artworkHash == nil {
                loadedArtworkHash = nil
                currentArtworkImage = nil
                artworkSeed = nil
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
        let newest = Dictionary(songs.map { ($0.id, $0) }, uniquingKeysWith: { _, last in last })
        let changed = Set(newest.keys)
        // A song that Undo brings back has the heart, the tags and the place on the disk it has now.
        for step in undoStack.indices {
            let old = undoStack[step].leaving.indices.filter { changed.contains(undoStack[step].leaving[$0].id) }
            Self.replace(old, in: &undoStack[step].leaving, with: newest)
        }
        for step in redoStack.indices {
            let old = redoStack[step].leaving.indices.filter { changed.contains(redoStack[step].leaving[$0].id) }
            Self.replace(old, in: &redoStack[step].leaving, with: newest)
        }
        let places = queue.indices.filter { changed.contains(queue[$0].id) }
        guard !places.isEmpty else { return }
        Self.replace(places, in: &queue, with: newest)
    }

    private static func replace(_ places: [Int], in songs: inout [Track], with newest: [UUID: Track]) {
        for place in places {
            if let updated = newest[songs[place].id] { songs[place] = updated }
        }
    }

    /// Every song the player would miss when its row were gone, with those that Undo in the queue brings back.
    var songsInUse: Set<UUID> {
        var songs = Set(queue.map(\.id))
        if let playing = currentTrack { songs.insert(playing.id) }
        if let held = activeAuditionSnapshot {
            songs.formUnion(held.queue.map(\.id))
            if let track = held.track { songs.insert(track.id) }
        }
        for step in undoStack + redoStack {
            songs.formUnion(step.trackIDs)
            songs.formUnion(step.leaving.map(\.id))
        }
        return songs
    }

    /// A sync brought another file for this song. Returns `false` while the one before is played or ready to follow: it has to
    /// be opened again when the output changes.
    func takeNewFile(of song: Track) -> Bool {
        let isInUse = currentTrack?.id == song.id || nextTrackCandidate()?.id == song.id
            || activeAuditionSnapshot?.track?.id == song.id
        if var held = activeAuditionSnapshot {
            for place in held.queue.indices where held.queue[place].id == song.id { held.queue[place].filePath = song.filePath }
            activeAuditionSnapshot = held
        }
        syncUpdatedTracks([song])
        return !isInUse
    }

    /// A download from a server changed its folder. The song that plays goes on, and the queue finds the others again.
    func songFileDidMove(from oldPath: String, to newPath: String) {
        engine.songFileDidMove(from: oldPath, to: newPath)
        if var held = activeAuditionSnapshot {
            if held.track?.filePath == oldPath { held.track?.filePath = newPath }
            for place in held.queue.indices where held.queue[place].filePath == oldPath {
                held.queue[place].filePath = newPath
            }
            activeAuditionSnapshot = held
        }
        if var playing = currentTrack, playing.filePath == oldPath {
            playing.filePath = newPath
            currentTrack = playing
        }
        for step in undoStack.indices {
            for place in undoStack[step].leaving.indices where undoStack[step].leaving[place].filePath == oldPath {
                undoStack[step].leaving[place].filePath = newPath
            }
        }
        for step in redoStack.indices {
            for place in redoStack[step].leaving.indices where redoStack[step].leaving[place].filePath == oldPath {
                redoStack[step].leaving[place].filePath = newPath
            }
        }
        let places = queue.indices.filter { queue[$0].filePath == oldPath }
        guard !places.isEmpty else { return }
        var next = queue
        for place in places { next[place].filePath = newPath }
        queue = next
        if nextTrackCandidate()?.filePath == newPath { refreshPreloadedNextTrack() }
    }

    // MARK: - Sleep Timer (Presets, Custom Minutes, Stop After N Songs, Extend, Fade-Out)

    public func setSleepTimer(minutes: Int?) {
        sleepTimerTickTask?.cancel()
        sleepTimerTickTask = nil
        sleepTimerMonotonicDeadline = nil
        sleepTimerPausedRemainingSeconds = nil
        sleepFadeTriggered = false
        sleepTimerEndOfSong = false
        sleepTimerRemainingSongs = nil
        cancelSleepFade()

        guard let minutes, minutes > 0 else {
            sleepTimerTargetDate = nil
            sleepTimerRemainingSeconds = nil
            isSleepTimerTimedActive = false
            sleepTimerMode = .off
            refreshPreloadedNextTrack()
            syncSleepTimerLiveSnapshot()
            updateSystemNowPlaying(includeArtwork: false, reloadWidget: false)
            return
        }

        let seconds = Double(minutes) * 60.0
        sleepTimerRemainingSeconds = seconds
        isSleepTimerTimedActive = true
        sleepTimerMode = .timed
        if isSomethingAudible {
            sleepTimerMonotonicDeadline = ContinuousClock.now.advanced(by: .seconds(seconds))
            sleepTimerTargetDate = Date().addingTimeInterval(seconds)
            startTimedSleepTimerTickLoop()
        } else {
            sleepTimerPausedRemainingSeconds = seconds
            sleepTimerTargetDate = nil
        }
        refreshPreloadedNextTrack()
        syncSleepTimerLiveSnapshot()
        updateSystemNowPlaying(includeArtwork: false, reloadWidget: false)
    }

    public func extendSleepTimer(byMinutes minutes: Int) {
        guard minutes > 0, isSleepTimerTimedActive else { return }
        let added = Double(minutes) * 60.0
        let currentRemaining = currentSleepTimerRemainingSeconds() ?? 0.0
        let newRemaining = currentRemaining + added
        sleepTimerRemainingSeconds = newRemaining
        if sleepFadeTriggered {
            sleepFadeTriggered = false
            cancelSleepFade()
        }
        if isSomethingAudible {
            sleepTimerPausedRemainingSeconds = nil
            sleepTimerMonotonicDeadline = ContinuousClock.now.advanced(by: .seconds(newRemaining))
            sleepTimerTargetDate = Date().addingTimeInterval(newRemaining)
            startTimedSleepTimerTickLoop()
        } else {
            sleepTimerPausedRemainingSeconds = newRemaining
            sleepTimerMonotonicDeadline = nil
            sleepTimerTargetDate = nil
        }
        syncSleepTimerLiveSnapshot()
        updateSystemNowPlaying(includeArtwork: false, reloadWidget: false)
    }

    public func setSleepTimer(songs count: Int) {
        let clamped = max(1, min(10, count))
        sleepTimerTickTask?.cancel()
        sleepTimerTickTask = nil
        sleepTimerTargetDate = nil
        sleepTimerMonotonicDeadline = nil
        sleepTimerPausedRemainingSeconds = nil
        sleepTimerRemainingSeconds = nil
        isSleepTimerTimedActive = false
        sleepFadeTriggered = false
        sleepTimerRemainingSongs = clamped
        sleepTimerEndOfSong = (clamped == 1)
        sleepTimerMode = (clamped == 1) ? .endOfSong : .off
        cancelSleepFade()
        refreshPreloadedNextTrack()
        syncSleepTimerLiveSnapshot()
        updateSystemNowPlaying(includeArtwork: false, reloadWidget: false)
    }

    /// The sleep timer counts while there is something to hear, a song or a radio station.
    private var isSomethingAudible: Bool { isPlaying || liveRadio?.isOn == true }

    private func beginSleepFade(seconds: Double) {
        if isPlaying {
            engine.beginSleepFadeOut(durationSeconds: seconds)
        } else {
            liveRadio?.player.fadeOut(over: seconds, stopping: false)
        }
    }

    private func cancelSleepFade() {
        engine.cancelSleepFadeOut()
        liveRadio?.player.cancelFadeOut()
    }

    private func currentSleepTimerRemainingSeconds() -> Double? {
        if let paused = sleepTimerPausedRemainingSeconds {
            return max(0.0, paused)
        }
        if let deadline = sleepTimerMonotonicDeadline {
            let diff = ContinuousClock.now.duration(to: deadline)
            let seconds = Double(diff.components.seconds) + Double(diff.components.attoseconds) * 1e-18
            return max(0.0, seconds)
        }
        return nil
    }

    private func pauseSleepTimerCountdownIfNeeded() {
        // The radio takes over from the song: the countdown goes on.
        guard liveRadio?.isOn != true else { return }
        guard isSleepTimerTimedActive, sleepTimerMonotonicDeadline != nil else { return }
        let remaining = currentSleepTimerRemainingSeconds() ?? 0.0
        sleepTimerTickTask?.cancel()
        sleepTimerTickTask = nil
        sleepTimerMonotonicDeadline = nil
        sleepTimerTargetDate = nil
        sleepTimerPausedRemainingSeconds = remaining
        if sleepFadeTriggered {
            sleepFadeTriggered = false
            cancelSleepFade()
        }
        if !isAppInBackground {
            sleepTimerRemainingSeconds = remaining
        }
        syncSleepTimerLiveSnapshot()
    }

    private func resumeSleepTimerCountdownIfNeeded() {
        guard isSleepTimerTimedActive, let paused = sleepTimerPausedRemainingSeconds else { return }
        sleepTimerPausedRemainingSeconds = nil
        let remaining = max(0.0, paused)
        if remaining <= 0.05 {
            completeSleepTimerStop()
            return
        }
        sleepTimerMonotonicDeadline = ContinuousClock.now.advanced(by: .seconds(remaining))
        sleepTimerTargetDate = Date().addingTimeInterval(remaining)
        if !isAppInBackground {
            sleepTimerRemainingSeconds = remaining
        }
        syncSleepTimerLiveSnapshot()
        startTimedSleepTimerTickLoop()
    }

    private func startTimedSleepTimerTickLoop() {
        sleepTimerTickTask?.cancel()
        sleepTimerTickTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                guard let self, let remainingNow = self.currentSleepTimerRemainingSeconds() else { break }
                let fadeWindow = self.sleepTimerFadeOutSeconds

                if remainingNow <= fadeWindow && !self.sleepFadeTriggered {
                    self.sleepFadeTriggered = true
                    self.beginSleepFade(seconds: max(0.5, remainingNow))
                }
                if remainingNow <= 0.05 {
                    self.completeSleepTimerStop()
                    break
                }

                // In background, avoid 1 Hz @Published churn by sleeping directly to the fade boundary or expiry.
                let sleepDuration: Double
                if self.isAppInBackground {
                    if !self.sleepFadeTriggered && remainingNow > fadeWindow {
                        sleepDuration = max(0.25, remainingNow - fadeWindow)
                    } else {
                        sleepDuration = max(0.10, remainingNow)
                    }
                } else {
                    sleepDuration = min(1.0, max(0.10, remainingNow))
                }

                try? await Task.sleep(for: .seconds(sleepDuration))
                guard !Task.isCancelled, let remainingAfter = self.currentSleepTimerRemainingSeconds() else { break }

                if !self.isAppInBackground {
                    let prevWhole = self.sleepTimerRemainingSeconds.map { Int(clamped: $0.rounded(.up)) }
                    let nextWhole = Int(clamped: remainingAfter.rounded(.up))
                    if prevWhole != nextWhole || remainingAfter <= fadeWindow {
                        self.sleepTimerRemainingSeconds = remainingAfter
                    }
                }

                let activeFadeWindow = self.sleepTimerFadeOutSeconds
                if remainingAfter <= activeFadeWindow && !self.sleepFadeTriggered {
                    self.sleepFadeTriggered = true
                    self.beginSleepFade(seconds: max(0.5, remainingAfter))
                }

                if remainingAfter <= 0.05 {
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
        sleepTimerMonotonicDeadline = nil
        sleepTimerPausedRemainingSeconds = nil
        sleepTimerRemainingSeconds = nil
        isSleepTimerTimedActive = false
        sleepFadeTriggered = false
        sleepTimerRemainingSongs = nil
        sleepTimerEndOfSong = true
        sleepTimerMode = .endOfSong
        // Chosen in the last seconds of a countdown, whose fade would still stop the music in the middle of the song.
        cancelSleepFade()

        // Prevent gapless advance and apply gentle fade-out at the end of the current track
        engine.setStopAtEndOfCurrentTrack(true, fadeOutSeconds: sleepTimerFadeOutSeconds)
        refreshPreloadedNextTrack()
        syncSleepTimerLiveSnapshot()
        updateSystemNowPlaying(includeArtwork: false, reloadWidget: false)
    }

    public func setSleepTimerEndOfAlbum() {
        sleepTimerTickTask?.cancel()
        sleepTimerTickTask = nil
        sleepTimerTargetDate = nil
        sleepTimerMonotonicDeadline = nil
        sleepTimerPausedRemainingSeconds = nil
        sleepTimerRemainingSeconds = nil
        isSleepTimerTimedActive = false
        sleepFadeTriggered = false
        sleepTimerRemainingSongs = nil
        sleepTimerEndOfSong = false
        sleepTimerMode = .endOfAlbum
        cancelSleepFade()
        refreshPreloadedNextTrack()
        syncSleepTimerLiveSnapshot()
        updateSystemNowPlaying(includeArtwork: false, reloadWidget: false)
    }

    public func setSleepTimerEndOfQueue() {
        sleepTimerTickTask?.cancel()
        sleepTimerTickTask = nil
        sleepTimerTargetDate = nil
        sleepTimerMonotonicDeadline = nil
        sleepTimerPausedRemainingSeconds = nil
        sleepTimerRemainingSeconds = nil
        isSleepTimerTimedActive = false
        sleepFadeTriggered = false
        sleepTimerRemainingSongs = nil
        sleepTimerEndOfSong = false
        sleepTimerMode = .endOfQueue
        cancelSleepFade()
        refreshPreloadedNextTrack()
        syncSleepTimerLiveSnapshot()
        updateSystemNowPlaying(includeArtwork: false, reloadWidget: false)
    }

    public func cancelSleepTimer() {
        sleepTimerTickTask?.cancel()
        sleepTimerTickTask = nil
        sleepTimerTargetDate = nil
        sleepTimerMonotonicDeadline = nil
        sleepTimerPausedRemainingSeconds = nil
        sleepTimerRemainingSeconds = nil
        isSleepTimerTimedActive = false
        sleepTimerEndOfSong = false
        sleepTimerRemainingSongs = nil
        sleepTimerMode = .off
        sleepFadeTriggered = false
        cancelSleepFade()
        refreshPreloadedNextTrack()
        syncSleepTimerLiveSnapshot()
        updateSystemNowPlaying(includeArtwork: false, reloadWidget: false)
    }

    /// Why nothing is heard, for pages that lie over the player and hide its message.
    var silenceReason: String? {
        guard !isPlaying, let problem = lastPlaybackError, !problem.isEmpty else { return nil }
        return problem
    }

    public func clearPlaybackError() {
        lastPlaybackError = nil
    }

    // MARK: - Background Loudness Levelling Scanner

    public func startBackgroundLoudnessScan() {
        guard let loudnessScanner else { return }
        loudnessBackgroundPolicy.setStoppedByUser(false)
        if enableSystemIntegration && loudnessLevellingEnabled {
            MobileLoudnessBackgroundScanner.scheduleBackgroundProcessingIfNeeded()
        }
        let onProgress: @Sendable (MobileLoudnessScanProgress) -> Void = { [weak self] progress in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.isScanningLoudness = progress.isRunning
                self.loudnessScannedCount = progress.completed
                self.loudnessTotalNeedingScan = progress.total
                if progress.isRunning && progress.total > 0 {
                    self.loudnessScanProgressText = String(localized: "Analyzing loudness (\(progress.completed) of \(progress.total))")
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
        loudnessScanStart?.cancel()
        loudnessScanStart = Task {
            // A widget or the lock screen can start the app without showing it.
            await MobileBackgroundWork.waitUntilForeground()
            guard !Task.isCancelled else { return }
            await loudnessScanner.startScanningIfNeeded(
                onProgress: onProgress,
                onTrackScanned: onTrackScanned
            )
        }
    }

    /// The overnight task measures on its own. This scan would run beside the music with the screen off.
    private func pauseLoudnessScanInBackground() {
        guard let loudnessScanner else { return }
        Task {
            guard await loudnessScanner.isCurrentlyScanning() else { return }
            await stopBackgroundLoudnessScan(cancelScheduledBackgroundTask: false)
            startBackgroundLoudnessScan()
        }
    }

    public func stopBackgroundLoudnessScan() async {
        await stopBackgroundLoudnessScan(cancelScheduledBackgroundTask: true)
    }

    private func stopBackgroundLoudnessScan(cancelScheduledBackgroundTask: Bool) async {
        loudnessScanStart?.cancel()
        if cancelScheduledBackgroundTask {
            loudnessBackgroundPolicy.setStoppedByUser(true)
            if enableSystemIntegration {
                MobileLoudnessBackgroundScanner.cancelScheduledBackgroundProcessing()
            }
        }
        await loudnessScanner?.cancel()
        isScanningLoudness = false
        loudnessScanProgressText = nil
    }

    // MARK: - Memory Management

    /// Synchronizes cold-launch background playback mode when iOS starts the app in `.background`
    /// (Widget, Control Center, Lock Screen, AirPods, or CarPlay) without posting `didEnterBackgroundNotification`.
    internal func syncInitialBackgroundStateIfNeeded() {
        guard MobileBackgroundWork.isInBackground() else { return }
        isAppInBackground = true
        engine.setBackgroundPlaybackMode(true)
    }

    /// Releases retained UI artwork images and switches audio engine into battery-saving
    /// background IO / poll cadence to keep screen-off RAM < 50 MB and minimize wakeups.
    public func handleEnterBackground() {
        isAppInBackground = true
        checkpointSession()
        flushPendingHearingDoseIfNeeded(force: true)
        waveform.cancel()
        currentArtworkImage = nil
        loadedArtworkHash = nil
        engine.setBackgroundPlaybackMode(true)
        pauseLoudnessScanInBackground()
        if isSleepTimerTimedActive && sleepTimerMonotonicDeadline != nil {
            startTimedSleepTimerTickLoop()
        }
        // The library lies in a folder shared with the widgets. iOS ends an app that is suspended while it writes there.
        let time = MobileBackgroundTime("Save")
        backgroundSaveTask = Task { @MainActor in
            await persistActiveSavedQueueSnapshotIfNeeded()
            await waitForPendingQueueWrites()
            await database?.waitForEarlierWork()
            await waitForSavedSession()
            time.end()
        }
    }

    /// With the screen off only the music keeps the app awake. When it stops, on the Lock Screen, with the headphones or at
    /// the end of the queue, the place in the song is still being written, and iOS ends an app it suspends in the middle.
    private func saveBeforeSleep() {
        let time = MobileBackgroundTime("Music stopped")
        lastSaveBeforeSleep = Task { @MainActor in
            await persistActiveSavedQueueSnapshotIfNeeded()
            await waitForPendingQueueWrites()
            await hearingDoseFlushTask?.value
            await database?.waitForEarlierWork()
            await waitForSavedSession()
            time.end()
        }
    }

    /// Restores low-latency foreground cadence and downscaled artwork thumbnail on return.
    public func handleEnterForeground() {
        isAppInBackground = false
        if scrobbleManager != nil && !pendingScrobbles.isEmpty && !syncingScrobbles {
            scheduleScrobbleSync()
        }
        if enableSystemIntegration {
            cachedOutputVolume = max(0.001, min(1.0, Double(AVAudioSession.sharedInstance().outputVolume)))
        }
        engine.setBackgroundPlaybackMode(false)
        if isSleepTimerTimedActive {
            sleepTimerRemainingSeconds = currentSleepTimerRemainingSeconds()
            if sleepTimerMonotonicDeadline != nil {
                startTimedSleepTimerTickLoop()
            }
        }
        if let track = currentTrack {
            let needsArtworkOrLyrics = currentArtworkImage == nil
                || lastLoadedLyricsTrackID != track.id
                || (track.artworkHash != nil && colouredArtworkHash != track.artworkHash)
            if needsArtworkOrLyrics {
                loadArtworkAndLyricsAsync(for: track)
            }
            if waveform.loadedTrackID != track.id {
                waveform.load(track, accessResolver: engine.securityScopedAccessResolver)
            }
        }
        if enableSystemIntegration && isPlaying {
            syncLiveActivity()
        }
    }

    // MARK: - Testing Hook for Deterministic Play Threshold Verification

    /// Advances the real listened-seconds accumulator deterministically for unit tests.
    public func recordListeningElapsedForTesting(seconds: Double) async {
        guard currentTrack != nil, seconds > 0 else { return }
        playSessionAccumulatedSeconds += seconds
        checkScrobbleThreshold()
        await checkAndRecordPlayThresholdIfCrossed()
    }

    // MARK: - Private Playback & Gapless Coordination

    private func resolvePlayableTrack(_ original: Track, queueIndex: Int?) -> (track: Track, existsOnDisk: Bool) {
        let lease = engine.securityScopedAccessResolver?(original.filePath)
        defer { lease?() }
        if let resolved = MobileTrackPathResolver.resolveFileURL(for: original, musicDirectoryURL: musicDirectoryURL) {
            if resolved.didRelocate {
                var healed = original
                healed.filePath = resolved.url.path
                if let queueIndex, queue.indices.contains(queueIndex), queue[queueIndex].id == healed.id {
                    queue[queueIndex] = healed
                }
                if let database {
                    let path = healed.filePath
                    Task.detached(priority: .utility) {
                        // The queued copy may be older than the library's, so only its path is new.
                        _ = try? await database.changeMobileTracks([original.id]) { song in
                            song.filePath = path
                            return true
                        }
                    }
                }
                return (healed, true)
            }
            return (original, true)
        }
        return (original, false)
    }

    /// iOS moves songs of a linked iCloud folder back to iCloud when it needs room. Playing one asks for it again.
    private func missingFileMessage(for track: Track) -> String {
        let url = URL(fileURLWithPath: track.filePath)
        let lease = engine.securityScopedAccessResolver?(track.filePath)
        defer { lease?() }
        guard MobileImportManager.isOnlyInCloud(url) else {
            return String(localized: "This song's file can't be found.")
        }
        try? FileManager.default.startDownloadingUbiquitousItem(at: url)
        return String(localized: "This song is still in iCloud. It is being downloaded now. Try again in a moment.")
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
            return String(localized: "This song's file can't be found.")
        }
        return UserFacingErrorFormatter.format(error, fallback: String(localized: "This song couldn't be played."))
    }

    private enum ServerFetch {
        case fetched
        case failed(String)
        case overtaken
    }

    /// Fetches the song at the current place from its music server, because its file is gone. Something else can be started
    /// meanwhile, and Pause can be pressed.
    private func fetchCurrentSong(
        _ track: Track, from server: MobileOpenSubsonicStore, at position: Double, generation: Int
    ) async -> ServerFetch {
        engine.stop()
        currentTime = position
        isPlaying = true
        playbackStatus = .loading
        loadArtworkAndLyricsAsync(for: track)
        updateSystemNowPlaying(includeArtwork: false, reloadWidget: false)
        // With the screen off iOS would put the silent app to sleep.
        let time = MobileBackgroundTime("Song from a server")
        defer { time.end() }
        do {
            let fetch = Task { try await server.fetchAgain(track) }
            serverFetch = fetch
            let answer = try await fetch.value
            guard generation == playbackGeneration, queue.indices.contains(currentQueueIndex),
                  queue[currentQueueIndex].id == track.id else { return .overtaken }
            guard let fetched = answer, FileManager.default.fileExists(atPath: fetched.filePath) else {
                return .failed(missingFileMessage(for: track))
            }
            let places = queue.indices.filter { queue[$0].id == fetched.id }
            Self.replace(places, in: &queue, with: [fetched.id: fetched])
            return .fetched
        } catch {
            guard generation == playbackGeneration else { return .overtaken }
            return .failed(MobileOpenSubsonicStore.plainMessage(
                error, fallback: String(localized: "Couldn't stream song from server.")
            ))
        }
    }

    /// Incremented whenever the user pauses or headphones disconnect, so an in-flight advance stays paused.
    private var pauseIntentCount: UInt64 = 0

    private func startPlayingCurrentQueueIndex(
        startAtSeconds: Double,
        startPaused: Bool,
        autoSkipMissingCount: Int = 0,
        waitingPlace: QueuePlace? = nil,
        fetchesFromServer: Bool = true,
        preserveInterruptionState: Bool = false
    ) async {
        guard queue.indices.contains(currentQueueIndex) else { return }
        var startPaused = startPaused
        var preserveInterruptionState = preserveInterruptionState
        let pauseMarkAtEntry = pauseIntentCount
        let wasInterruptedAtEntry = engine.isInterrupted
        var skipsLeft = autoSkipMissingCount
        /// A server that did not send one song is not asked for the next hundred as well. Those without a file are skipped then.
        var mayFetch = fetchesFromServer
        /// When music is moving on by itself, a missing, damaged or unsupported song is skipped so the music goes on.
        func skippedToNextSong() async -> Bool {
            guard skipsLeft > 0 else { return false }
            if currentQueueIndex + 1 < queue.count {
                currentQueueIndex += 1
            } else if repeatMode == .all, sleepTimerMode != .endOfQueue {
                currentQueueIndex = 0
            } else {
                return false
            }
            await startPlayingCurrentQueueIndex(
                startAtSeconds: 0.0,
                startPaused: startPaused,
                autoSkipMissingCount: skipsLeft - 1,
                waitingPlace: waitingPlace,
                fetchesFromServer: mayFetch,
                preserveInterruptionState: preserveInterruptionState
            )
            return true
        }
        playbackGeneration += 1
        let generation = playbackGeneration
        // Only right after the start of the app: without the saved room response the first seconds would sound different.
        // Whatever is started last goes on.
        if storedImpulseTask != nil, convolutionSettings.isEffectivelyActive {
            await waitForStoredImpulse()
            guard generation == playbackGeneration, queue.indices.contains(currentQueueIndex) else { return }
        }
        // A drive that goes away takes thousands of songs with it. They are passed in one go: a start of its own for each,
        // which writes down the whole queue every time, held up the app for minutes.
        var place = currentQueueIndex
        while skipsLeft > 0, !resolvePlayableTrack(queue[place], queueIndex: place).existsOnDisk {
            if mayFetch, musicServer?.canFetchAgain(queue[place]) == true { break }
            if place + 1 < queue.count {
                place += 1
            } else if repeatMode == .all, sleepTimerMode != .endOfQueue {
                place = 0
            } else {
                break
            }
            skipsLeft -= 1
        }
        if place != currentQueueIndex { currentQueueIndex = place }
        let resolution = resolvePlayableTrack(queue[currentQueueIndex], queueIndex: currentQueueIndex)
        let track = withMeasuredLoudness(resolution.track)
        let limit = track.effectiveDurationSeconds
        let position = max(0, min(startAtSeconds, limit > 0 ? limit : startAtSeconds))
        currentTime = position
        persistImplicitSession()

        // Explicitly refuse DSD & WMA via SupportedMobileFormats with clear one-line reason
        let decision = MobileAudioEngine.validateFormatWithoutReading(for: track)
        if case .refused(_, let reason) = decision {
            if await skippedToNextSong() { return }
            engine.stop()
            currentTrack = track
            isCurrentTrackLoved = track.isLoved
            currentTime = 0.0
            duration = track.effectiveDurationSeconds
            lastPlaybackError = reason
            waitAt(waitingPlace ?? QueuePlace(index: currentQueueIndex, trackID: track.id, seconds: 0.0))
            isPlaying = false
            playbackStatus = .stopped
            MobileHaptics.error()
            updateSystemNowPlaying(includeArtwork: false, reloadWidget: true)
            return
        }

        currentTrack = track
        isCurrentTrackLoved = track.isLoved
        duration = track.effectiveDurationSeconds
        lastPlaybackError = nil
        clearABLoop()
        restoreLyricsOffset(for: track)
        resetPlaySession(for: track)
        Task { @MainActor [weak self] in
            await self?.refreshBookmarksForCurrentTrack()
            await self?.refreshPracticeLoopsForCurrentTrack()
        }

        var serverProblem: String?
        if !resolution.existsOnDisk, mayFetch, let musicServer, musicServer.canFetchAgain(track) {
            if startPaused, !preserveInterruptionState {
                // At the start of the app nothing is asked of a server. The song is fetched once Play is pressed.
                engine.stop()
                waitAt(QueuePlace(index: currentQueueIndex, trackID: track.id, seconds: position))
                isPlaying = false
                playbackStatus = .stopped
                updateSystemNowPlaying(includeArtwork: false, reloadWidget: true)
                return
            }
            mayFetch = false
            let silencedBefore = engine.interruptionsEndedInSilence
            let fetch = await fetchCurrentSong(track, from: musicServer, at: position, generation: generation)
            if case .overtaken = fetch { return }
            // A call that came while the song was on its way, or at the end of the song before, keeps this one silent and
            // the music goes on after it. Something that had the sound already when Play was pressed doesn't count.
            let heedsCalls = preserveInterruptionState || !wasInterruptedAtEntry
            let waitsForCall = heedsCalls && engine.isInterrupted && isPlaying
            if waitsForCall { engine.resumeWhenCurrentInterruptionEnds() }
            startPaused = waitsForCall || !isPlaying
                || (heedsCalls && engine.interruptionsEndedInSilence != silencedBefore)
            preserveInterruptionState = waitsForCall
            switch fetch {
            case .overtaken:
                return
            case .fetched:
                await startPlayingCurrentQueueIndex(
                    startAtSeconds: currentTime,
                    startPaused: startPaused,
                    autoSkipMissingCount: skipsLeft,
                    waitingPlace: waitingPlace,
                    fetchesFromServer: false,
                    preserveInterruptionState: preserveInterruptionState
                )
                return
            case .failed(let message):
                serverProblem = message
                // Pause was pressed while the song was on its way. No other song starts then.
                if !isPlaying { skipsLeft = 0 }
            }
        }

        if !resolution.existsOnDisk {
            logger.error("Missing audio file at \(track.filePath, privacy: .private) (relative: \(track.relativePath ?? "", privacy: .private))")
            if await skippedToNextSong() { return }
            engine.stop()
            // Without this the cover and the lyrics of the song before would stay under the name of this one.
            waitAt(waitingPlace ?? QueuePlace(index: currentQueueIndex, trackID: track.id, seconds: position))
            lastPlaybackError = serverProblem ?? missingFileMessage(for: currentTrack ?? track)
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
        let next: Track? = rawNext.map { withMeasuredLoudness(resolvePlayableTrack($0, queueIndex: nextIndex).track) }
        let skipPreloadForSideBreak: Bool = {
            guard let next else { return false }
            return albumSessionController.upcomingSideBreakLabel(fromTrackID: track.id, toTrackID: next.id) != nil
        }()
        engine.isSequentialAlbumPlayback = isSequentialAlbumContext(current: track, next: next)

        let pausedWhileWaiting = !startPaused && (pauseIntentCount != pauseMarkAtEntry)
        let interruptedWhileWaiting = !startPaused && !wasInterruptedAtEntry && engine.isInterrupted
        let effectiveStartPaused = startPaused || pausedWhileWaiting || interruptedWhileWaiting
        let effectivePreserveInterruption = preserveInterruptionState || interruptedWhileWaiting
        if interruptedWhileWaiting && !pausedWhileWaiting {
            engine.resumeWhenCurrentInterruptionEnds()
        }

        loadArtworkAndLyricsAsync(for: track)
        isPlaying = !effectiveStartPaused
        // The song before may have been the last one of a sleep timer. This one ends as the timer wants it now.
        applyStopAtEnd(next: rawNext)

        do {
            try await engine.play(
                track: track,
                nextTrack: (sleepTimerEndOfSong || skipPreloadForSideBreak) ? nil : next,
                startAtSeconds: position,
                startPaused: effectiveStartPaused,
                preserveInterruptionState: effectivePreserveInterruption
            )
            guard generation == playbackGeneration else { return }
            // The queue may have changed while the file was opened. The song prepared to follow has to be the new one.
            if nextTrackCandidate()?.id != rawNext?.id { refreshPreloadedNextTrack() }
            // Play or Pause may have been pressed while the file was opened, so the player knows better than the request.
            let actuallyPlaying = engine.status == .playing
            if position == 0, actuallyPlaying {
                writeResumePosition(trackID: track.id, seconds: nil)
            }
            applyFormatSnapshotToTelemetry(engine.currentFormatSnapshot, fallbackTrack: track)
            if engine.currentFormatSnapshot.sampleRateHz > 0 && duration <= 0 {
                duration = track.effectiveDurationSeconds
            }
            isPlaying = actuallyPlaying
            if actuallyPlaying {
                isMiniPlayerDismissed = false
                resumeSleepTimerCountdownIfNeeded()
            }
            playbackStatus = actuallyPlaying ? .playing : .paused
            playSessionLastTickWallTime = actuallyPlaying ? Date() : nil
            if albumSessionController.isSessionActive {
                albumSessionController.handleTrackStarted(track, telemetry: telemetry)
                if !actuallyPlaying {
                    albumSessionController.handlePaused()
                }
            }
            updateSystemNowPlaying(includeArtwork: false, reloadWidget: true)
            persistActiveSavedQueueSnapshotAsync()
        } catch {
            guard generation == playbackGeneration else { return }
            if !(error is CancellationError), await skippedToNextSong() { return }
            engine.stop()
            lastPlaybackError = sanitizedUserFacingPlaybackError(for: error, filePath: track.filePath)
            waitAt(waitingPlace)
            isPlaying = false
            playbackStatus = .stopped
            MobileHaptics.error()
            updateSystemNowPlaying(includeArtwork: false, reloadWidget: true)
        }
    }

    /// Where the queue waits when a drive went away and none of the songs after it can be played.
    private struct QueuePlace {
        var index: Int
        var trackID: UUID
        var seconds: Double
    }

    /// The song shown can't be played, with its own cover, lyrics and marks. When every song was tried in vain, the queue
    /// goes back to where the music stopped, not to its last song.
    private func waitAt(_ place: QueuePlace?) {
        guard let place, queue.indices.contains(place.index), queue[place.index].id == place.trackID else { return }
        let track = queue[place.index]
        currentQueueIndex = place.index
        currentTrack = track
        isCurrentTrackLoved = track.isLoved
        currentTime = place.seconds
        duration = track.effectiveDurationSeconds
        clearABLoop()
        restoreLyricsOffset(for: track)
        resetPlaySession(for: track)
        loadArtworkAndLyricsAsync(for: track)
        Task { @MainActor [weak self] in
            await self?.refreshBookmarksForCurrentTrack()
            await self?.refreshPracticeLoopsForCurrentTrack()
        }
        persistActiveSavedQueueSnapshotAsync()
    }

    private func nextTrackCandidate() -> Track? {
        guard !queue.isEmpty else { return nil }
        if stopAfterCurrentTrack { return nil }
        if sleepTimerEndOfSong || sleepTimerMode == .endOfSong || sleepTimerRemainingSongs == 1 { return nil }
        if sleepTimerMode == .endOfQueue {
            guard currentQueueIndex + 1 < queue.count else { return nil }
            return queue[currentQueueIndex + 1]
        }
        if sleepTimerMode == .endOfAlbum {
            guard currentQueueIndex + 1 < queue.count else { return nil }
            let candidate = queue[currentQueueIndex + 1]
            if let cur = currentTrack,
               AlbumGrouper.canonicalAlbumKey(for: cur) != AlbumGrouper.canonicalAlbumKey(for: candidate) {
                return nil
            }
            return candidate
        }
        if repeatMode == .one, queue.indices.contains(currentQueueIndex) {
            return queue[currentQueueIndex]
        }
        if currentQueueIndex + 1 < queue.count {
            return queue[currentQueueIndex + 1]
        }
        if repeatMode == .all {
            return queue.first
        }
        return nil
    }

    /// While a passage repeats, no song follows. A crossfade would play the next one over the end of the passage.
    private func holdNextSongWhileLooping() {
        guard loopHoldsNextSong != isABLoopActive else { return }
        loopHoldsNextSong = isABLoopActive
        refreshPreloadedNextTrack()
    }

    private func refreshPreloadedNextTrack() {
        guard let currentTrack else { return }
        let next = nextTrackCandidate()
        let crossesSideBreak = next.map {
            albumSessionController.upcomingSideBreakLabel(fromTrackID: currentTrack.id, toTrackID: $0.id) != nil
        } ?? false
        applyStopAtEnd(next: next)
        engine.isSequentialAlbumPlayback = isSequentialAlbumContext(current: currentTrack, next: next)
        engine.preloadNextTrack(crossesSideBreak || isABLoopActive ? nil : next.map { withMeasuredLoudness($0) })
    }

    /// Whether the song fades out and the music stops with it, or the next one follows.
    private func applyStopAtEnd(next: Track?) {
        let shouldStopAtEnd = stopAfterCurrentTrack
            || (sleepTimerMode == .endOfSong)
            || (sleepTimerRemainingSongs == 1)
            || ((sleepTimerMode == .endOfAlbum || sleepTimerMode == .endOfQueue) && next == nil)
        let fadeDuration = stopAfterCurrentTrack ? 0.25 : sleepTimerFadeOutSeconds
        engine.setStopAtEndOfCurrentTrack(shouldStopAtEnd, fadeOutSeconds: fadeDuration)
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
            if newStatus == .paused, self.isPlaying { self.checkpointSession() }
            self.playbackStatus = newStatus
            // While the next song is opened, the button keeps showing what the listener asked for.
            guard newStatus != .loading else {
                self.updateSystemNowPlaying(includeArtwork: false, reloadWidget: false)
                return
            }
            self.isPlaying = (newStatus == .playing)
            if self.isABLoopActive {
                // A jump back from the end of a song opens it again, together with the song after it.
                Task { @MainActor [weak self] in
                    guard let self, self.isABLoopActive else { return }
                    self.refreshPreloadedNextTrack()
                }
            }
            if newStatus == .playing {
                self.isMiniPlayerDismissed = false
                self.playSessionLastTickWallTime = Date()
                self.resumeSleepTimerCountdownIfNeeded()
            } else {
                self.recordListeningWallClockTick()
                if newStatus == .paused {
                    self.pauseSleepTimerCountdownIfNeeded()
                }
            }
            self.updateSystemNowPlaying(includeArtwork: false, reloadWidget: true)
        }

        engine.onProgressUpdated = { [weak self] elapsed, total in
            guard let self else { return }
            self.currentTime = elapsed
            if total > 0 {
                self.duration = total
            }
            if Self.shouldJumpForPractice(engineArmed: self.engine.isEngineLoopArmed,
                                          transitioning: self.isChangingPracticeLoop),
               let loopStart = self.abLoopStartSeconds,
               let loopEnd = self.abLoopEndSeconds,
               loopEnd > loopStart + 0.25,
               elapsed >= loopEnd,
               Date().timeIntervalSince(self.lastABLoopJumpWallTime) >= 0.35 {
                self.lastABLoopJumpWallTime = Date()
                self.seek(to: loopStart)
                return
            }
            self.recordListeningWallClockTick()
            if self.albumSessionController.isSessionActive, let cur = self.currentTrack {
                let effectiveDuration = total > 0 ? total : cur.effectiveDurationSeconds
                self.albumSessionController.handleProgress(
                    trackID: cur.id,
                    positionSeconds: elapsed,
                    durationSeconds: effectiveDuration
                )
            }
            if !self.playSessionHasRecordedPlay,
               !self.playSessionIsRecordingThreshold,
               let cur = self.currentTrack,
               self.playSessionTrackID == cur.id,
               self.playSessionAccumulatedSeconds >= self.playThresholdSeconds(for: cur) {
                self.playSessionIsRecordingThreshold = true
                Task { @MainActor in
                    await self.checkAndRecordPlayThresholdIfCrossed()
                }
            }
            self.notePosition(elapsed)
            if self.enableSystemIntegration,
               Date().timeIntervalSince(self.lastNowPlayingProgressCheck) >= 1.0 {
                let now = Date()
                self.lastNowPlayingProgressCheck = now
                let told = self.toldNowPlayingPlace
                if Self.needsNewPlace(elapsed, told: told.seconds, after: now.timeIntervalSince(told.at), rate: self.playbackRate) {
                    self.toldNowPlayingPlace = (elapsed, now)
                    self.nowPlayingController.updatePlaybackProgress(
                        elapsedSeconds: elapsed,
                        status: self.playbackStatus,
                        playbackRate: self.playbackRate
                    )
                }
                // A repeating passage goes on past the time at which the song would have ended. Without this, the card on
                // the Lock Screen would take the music for stopped. Jumping back by hand can do the same to the widgets.
                let repeats = self.engine.isEngineLoopArmed || self.isABLoopActive
                if Date().timeIntervalSince(self.lastLoopCardRenewal) >= (repeats ? 30 : 600) {
                    self.lastLoopCardRenewal = Date()
                    self.updateSystemNowPlaying(includeArtwork: false, reloadWidget: false)
                }
            }
        }

        engine.onGaplessTrackAdvanced = { [weak self] newTrack, formatSnapshot in
            guard let self else { return }
            let generation = self.playbackGeneration
            Task { @MainActor in
                guard generation == self.playbackGeneration else { return }
                await self.handleGaplessAdvance(to: newTrack, formatSnapshot: formatSnapshot)
            }
        }

        engine.onStreamCompleted = { [weak self] in
            guard let self else { return }
            let generation = self.playbackGeneration
            let pauseMark = self.pauseIntentCount
            Task { @MainActor in
                guard generation == self.playbackGeneration else { return }
                await self.handleStreamCompleted(pauseMarkBeforeAdvance: pauseMark)
            }
        }

        engine.onSleepFadeFinished = { [weak self] in
            guard let self else { return }
            self.completeSleepTimerStop()
        }

        engine.onRunningFadesChanged = { [weak self] in
            self?.syncEngineDSPStagesToTelemetry()
        }

        engine.onRouteChangedWithReason = { [weak self] kind, name, reason in
            guard let self else { return }
            self.handleRouteChange(kind: kind, name: name, reason: reason)
        }

        engine.onHeadphonesUnplugged = { [weak self] in
            guard let self else { return }
            self.pauseIntentCount &+= 1
            self.checkpointSession()
            self.pauseSleepTimerCountdownIfNeeded()
            if self.albumSessionController.isSessionActive {
                self.albumSessionController.handlePaused()
            }
            self.isPlaying = false
            self.playbackStatus = self.currentTrack == nil ? .stopped : .paused
            self.updateSystemNowPlaying(includeArtwork: false, reloadWidget: true)
        }

        engine.onInterruptionStateChanged = { [weak self] isPausedByInterruption in
            guard let self else { return }
            if self.albumSessionController.isSessionActive {
                if isPausedByInterruption {
                    self.albumSessionController.handlePaused()
                } else {
                    self.albumSessionController.handleResumed()
                }
            }
            if isPausedByInterruption {
                self.pauseSleepTimerCountdownIfNeeded()
            } else {
                self.resumeSleepTimerCountdownIfNeeded()
            }
        }

        engine.onMediaServicesReset = { [weak self] in
            guard let self else { return }
            guard self.enableSystemIntegration else { return }
            self.attachOutputVolumeObserver()
            self.nowPlayingController.activate()
            self.updateSystemNowPlaying(includeArtwork: false, reloadWidget: true)
            if let img = self.currentArtworkImage {
                let trackID = self.currentTrack?.id
                Task.detached(priority: .utility) { [weak self] in
                    let data = img.jpegData(compressionQuality: 0.82)
                    await MainActor.run { [weak self] in
                        guard let self, self.currentTrack?.id == trackID else { return }
                        self.updateSystemNowPlaying(includeArtwork: true, artworkData: data, reloadWidget: false)
                    }
                }
            }
        }

        engine.onError = { [weak self] message in
            guard let self else { return }
            self.logger.error("Audio engine reported error: \(message, privacy: .public)")
            let lower = message.lowercased()
            if lower.contains("file not found") || lower.contains("no such file") {
                self.lastPlaybackError = String(localized: "This song's file can't be found.")
            } else if message.contains("/Users/") || message.contains("/var/mobile/") || message.contains("CoreSimulator") {
                self.lastPlaybackError = String(localized: "This song couldn't be played.")
            } else {
                self.lastPlaybackError = message
            }
        }

        engine.onClippingMetricsChanged = { [weak self] metrics in
            guard let self else { return }
            self.clippingMetrics = metrics
        }

        engine.onPrivatePreviewCompleted = { [weak self] in
            guard let self else { return }
            self.activeEarMatchPreviewToken = nil
        }
    }

    /// The Lock Screen counts on by itself, and Apple says it need not be told the place often. Every second meant 3,600
    /// calls to the system for an hour of music with the screen off. It is told again when it would be a second off,
    /// such as in a repeating passage, and twice a minute in any case.
    nonisolated static func needsNewPlace(_ seconds: Double, told: Double, after passed: Double, rate: Double) -> Bool {
        guard passed < 30, passed >= 0 else { return true }
        return abs(told + passed * rate - seconds) > 1.0
    }

    private func handleGaplessAdvance(
        to newTrack: Track,
        formatSnapshot: MobileEngineFormatSnapshot
    ) async {
        // The next song is decoded two to three seconds ahead. Whoever asks in this time to stop after the song
        // gets the next one all the same, so it is shown and waits at its beginning.
        let endsSleepTimer = sleepTimerEndOfSong
            || sleepTimerMode == .endOfSong
            || sleepTimerRemainingSongs == 1
            || ((sleepTimerMode == .endOfAlbum || sleepTimerMode == .endOfQueue) && nextTrackCandidate() == nil)
        let stopsHere = endsSleepTimer || stopAfterCurrentTrack
        let generation = playbackGeneration
        let finishedTrack = currentTrack
        if let finished = finishedTrack {
            writeResumePosition(trackID: finished.id, seconds: nil)
            if albumSessionController.isSessionActive {
                let dur = finished.effectiveDurationSeconds
                albumSessionController.handleProgress(trackID: finished.id, positionSeconds: dur, durationSeconds: dur)
            }
        }
        finalizePlaySessionDurationIfNeeded()
        guard generation == playbackGeneration else { return }
        writeResumePosition(trackID: newTrack.id, seconds: nil)

        // Repeat One can be switched on when the next song is decoded already. That one then plays, and is the one repeated.
        let isRepeatedSong = queue.indices.contains(currentQueueIndex) && queue[currentQueueIndex].id == newTrack.id
        if repeatMode != .one || !isRepeatedSong || sleepTimerMode == .endOfAlbum || sleepTimerMode == .endOfQueue {
            if currentQueueIndex + 1 < queue.count && queue[currentQueueIndex + 1].id == newTrack.id {
                currentQueueIndex += 1
            } else if repeatMode == .all, currentQueueIndex + 1 >= queue.count, queue.first?.id == newTrack.id {
                currentQueueIndex = 0
            } else if currentQueueIndex + 1 < queue.count,
                      let forwardIdx = queue[(currentQueueIndex + 1)...].firstIndex(where: { $0.id == newTrack.id }) {
                // It was decoded before other songs were put in front of it. They follow now and are not left out.
                currentQueueIndex += 1
                originalPositions?.move(fromOffsets: IndexSet(integer: forwardIdx), toOffset: currentQueueIndex)
                queue.move(fromOffsets: IndexSet(integer: forwardIdx), toOffset: currentQueueIndex)
            } else if repeatMode == .all, currentQueueIndex + 1 < queue.count, queue.first?.id == newTrack.id {
                // The queue began again before these songs were put behind its last one. They follow now, not a round later.
                let added = IndexSet(integersIn: (currentQueueIndex + 1)..<queue.count)
                currentQueueIndex = 0
                originalPositions?.move(fromOffsets: added, toOffset: 1)
                queue.move(fromOffsets: added, toOffset: 1)
            } else if let idx = queue.firstIndex(where: { $0.id == newTrack.id }) {
                currentQueueIndex = idx
            }
        }

        // The player was given this song when the one before it began. A heart, stars or new tags since then are in the queue.
        let song = queue.indices.contains(currentQueueIndex) && queue[currentQueueIndex].id == newTrack.id
            ? withMeasuredLoudness(queue[currentQueueIndex]) : newTrack
        currentTrack = song
        isMiniPlayerDismissed = false
        isCurrentTrackLoved = song.isLoved
        // After a crossfade the song has been heard for some seconds, and the Lock Screen counts on from here.
        let heard = engine.currentTrack?.id == song.id ? engine.currentPlaybackTimeSeconds : 0.0
        currentTime = heard.isFinite ? max(0.0, min(heard, max(0.0, song.effectiveDurationSeconds))) : 0.0
        duration = song.effectiveDurationSeconds
        clearABLoop()
        restoreLyricsOffset(for: song)
        applyFormatSnapshotToTelemetry(formatSnapshot, fallbackTrack: song)
        syncEngineDSPStagesToTelemetry()
        resetPlaySession(for: song)
        playSessionLastTickWallTime = isPlaying ? Date() : nil

        if albumSessionController.isSessionActive {
            albumSessionController.handleTrackStarted(song, telemetry: telemetry)
            if let finishedID = finishedTrack?.id,
               let breakLabel = albumSessionController.upcomingSideBreakLabel(fromTrackID: finishedID, toTrackID: newTrack.id) {
                engine.pause()
                engine.seek(to: 0.0)
                isPlaying = false
                playbackStatus = .paused
                albumSessionController.handlePaused()
                albumSessionController.markPendingSideBreak(label: breakLabel)
            } else if !isPlaying {
                albumSessionController.handlePaused()
            }
        }

        loadArtworkAndLyricsAsync(for: song)
        Task { @MainActor [weak self] in
            await self?.refreshBookmarksForCurrentTrack()
            await self?.refreshPracticeLoopsForCurrentTrack()
        }
        if stopsHere {
            engine.pause()
            engine.seek(to: 0.0)
            currentTime = 0.0
            stopAfterCurrentTrack = false
            if endsSleepTimer { completeSleepTimerStop() }
        } else if let remainingSongs = sleepTimerRemainingSongs {
            let nextCount = remainingSongs - 1
            sleepTimerRemainingSongs = nextCount
            if nextCount == 1 {
                sleepTimerEndOfSong = true
                sleepTimerMode = .endOfSong
            }
            syncSleepTimerLiveSnapshot()
        }
        refreshPreloadedNextTrack()
        updateSystemNowPlaying(includeArtwork: false, reloadWidget: true)
        persistActiveSavedQueueSnapshotAsync()
        if !isPlaying {
            checkpointSession()
            if isAppInBackground { saveBeforeSleep() }
        }
    }

    func handleStreamCompleted() async {
        await handleStreamCompleted(pauseMarkBeforeAdvance: pauseIntentCount)
    }

    /// - Parameter askedByListener: Play was pressed after a song that had been the last one. The sound of another app that
    ///   began in the silence does not hold up the next song then.
    private func handleStreamCompleted(pauseMarkBeforeAdvance: UInt64, askedByListener: Bool = false) async {
        let generation = playbackGeneration
        // What the end of the music writes comes after the save that its silence began.
        defer {
            if isAppInBackground, !isPlaying {
                persistImplicitSession(immediate: true)
                saveBeforeSleep()
            }
        }
        let finishedTrack = currentTrack
        let brokeOff = engine.brokeOffBeforeTheEnd && duration - currentTime >= 15
        // The place shown on the page is where Play goes on, so a song that broke off keeps it there too.
        let place = brokeOff ? currentTime : 0.0
        if let finished = finishedTrack {
            // A drive that goes away ends a song too. Its place is kept, so that it can go on there later.
            if brokeOff {
                saveResumePosition()
            } else {
                writeResumePosition(trackID: finished.id, seconds: nil)
            }
            if !brokeOff, albumSessionController.isSessionActive {
                let dur = finished.effectiveDurationSeconds
                albumSessionController.handleProgress(trackID: finished.id, positionSeconds: dur, durationSeconds: dur)
            }
        }
        finalizePlaySessionDurationIfNeeded()
        guard generation == playbackGeneration else { return }
        currentTime = place
        persistImplicitSession()

        if stopAfterCurrentTrack {
            stopAfterCurrentTrack = false
            if brokeOff {
                engine.stop()
                playbackStatus = .stopped
            } else {
                let endsSleepTimer = sleepTimerEndOfSong
                    || sleepTimerMode == .endOfSong
                    || sleepTimerRemainingSongs == 1
                    || ((sleepTimerMode == .endOfAlbum || sleepTimerMode == .endOfQueue) && nextTrackCandidate() == nil)
                if endsSleepTimer {
                    completeSleepTimerStop()
                    return
                }
                // As after the sleep timer: the song was heard to its end, so Play goes on with the next one.
                engine.pause()
                playbackStatus = currentTrack == nil ? .stopped : .paused
                if albumSessionController.isSessionActive { albumSessionController.handlePaused() }
            }
            isPlaying = false
            currentTime = place
            persistActiveSavedQueueSnapshotAsync()
            updateSystemNowPlaying(includeArtwork: false, reloadWidget: true)
            return
        }

        // Check expiration against the pre-decrement count before mutating countdown state.
        let pendingRemainingSongsAfterAdvance: Int?
        if let remainingSongs = sleepTimerRemainingSongs {
            if remainingSongs <= 1 {
                completeSleepTimerStop()
                return
            }
            pendingRemainingSongsAfterAdvance = remainingSongs - 1
        } else {
            pendingRemainingSongsAfterAdvance = nil
            if sleepTimerEndOfSong || sleepTimerMode == .endOfSong {
                completeSleepTimerStop()
                return
            }
        }
        if (sleepTimerMode == .endOfAlbum || sleepTimerMode == .endOfQueue) && nextTrackCandidate() == nil {
            completeSleepTimerStop()
            return
        }

        // The passage ends with the song, which can be over before B was noticed, above all with the screen off.
        if !brokeOff, isABLoopActive, let loopStart = abLoopStartSeconds {
            currentTime = loopStart
            engine.seek(to: loopStart)
            engine.resume()
            updateSystemNowPlaying(includeArtwork: false, reloadWidget: false)
            return
        }

        // Resolve the next track BEFORE decrementing to `1` / arming `.endOfSong` so
        // `nextTrackCandidate()` returns the final track, advance to it first, and only
        // then arm `.endOfSong` so the final song plays to completion.
        if let next = nextTrackCandidate() {
            let pendingSideBreakLabel: String? = finishedTrack.flatMap {
                albumSessionController.upcomingSideBreakLabel(fromTrackID: $0.id, toTrackID: next.id)
            }
            // Where the queue waits if nothing after this song can be played: here, or at the song that is next.
            let brokenPlace: QueuePlace? = !brokeOff ? nil : finishedTrack.map {
                QueuePlace(index: currentQueueIndex, trackID: $0.id, seconds: place)
            }
            let advanceAndArmFinalSongIfNeeded: (Int) async -> Void = { autoSkipCount in
                if let nextCount = pendingRemainingSongsAfterAdvance {
                    self.sleepTimerRemainingSongs = nextCount
                }
                let shouldPauseForSideBreak = (pendingSideBreakLabel != nil)
                let pausedAtSeam = (self.pauseIntentCount != pauseMarkBeforeAdvance)
                let interruptedAtSeam = !askedByListener && self.engine.isInterrupted
                let shouldStartPaused = shouldPauseForSideBreak || pausedAtSeam || interruptedAtSeam
                let preserveInterruption = interruptedAtSeam && !pausedAtSeam && !shouldPauseForSideBreak
                if preserveInterruption {
                    self.engine.resumeWhenCurrentInterruptionEnds()
                }
                await self.startPlayingCurrentQueueIndex(
                    startAtSeconds: 0.0,
                    startPaused: shouldStartPaused,
                    autoSkipMissingCount: autoSkipCount,
                    waitingPlace: brokenPlace
                        ?? QueuePlace(index: self.currentQueueIndex, trackID: next.id, seconds: 0.0),
                    preserveInterruptionState: preserveInterruption
                )
                guard self.playbackStatus != .stopped else {
                    if pendingRemainingSongsAfterAdvance != nil {
                        self.cancelSleepTimer()
                    }
                    return
                }
                if let breakLabel = pendingSideBreakLabel, self.albumSessionController.isSessionActive {
                    self.albumSessionController.handlePaused()
                    self.albumSessionController.markPendingSideBreak(label: breakLabel)
                    self.updateSystemNowPlaying(includeArtwork: false, reloadWidget: true)
                }
                if let nextCount = pendingRemainingSongsAfterAdvance,
                   self.sleepTimerRemainingSongs == nextCount {
                    if nextCount == 1 {
                        self.sleepTimerEndOfSong = true
                        self.sleepTimerMode = .endOfSong
                        self.refreshPreloadedNextTrack()
                    }
                    self.syncSleepTimerLiveSnapshot()
                    self.updateSystemNowPlaying(includeArtwork: false, reloadWidget: false)
                }
            }

            if repeatMode == .one && sleepTimerMode != .endOfAlbum && sleepTimerMode != .endOfQueue {
                await advanceAndArmFinalSongIfNeeded(0)
                return
            }
            if currentQueueIndex + 1 < queue.count {
                currentQueueIndex += 1
                let others = repeatMode == .all ? queue.count - 1 : queue.count - currentQueueIndex - 1
                await advanceAndArmFinalSongIfNeeded(max(0, others))
                return
            } else if repeatMode == .all && next.id == queue.first?.id {
                currentQueueIndex = 0
                await advanceAndArmFinalSongIfNeeded(max(0, queue.count - 1))
                return
            }
        }

        if pendingRemainingSongsAfterAdvance != nil {
            completeSleepTimerStop()
            return
        }

        engine.stop()
        isPlaying = false
        playbackStatus = .stopped
        currentTime = place
        if brokeOff, let currentTrack, !resolvePlayableTrack(currentTrack, queueIndex: nil).existsOnDisk {
            lastPlaybackError = missingFileMessage(for: currentTrack)
        }
        if albumSessionController.isSessionActive {
            _ = await albumSessionController.endSession(playback: self)
        }
        if !brokeOff { heardToTheEnd = (generation, musicRequests, Date(), engine.currentRouteName) }
        persistActiveSavedQueueSnapshotAsync()
        updateSystemNowPlaying(includeArtwork: false, reloadWidget: true)
    }

    private func completeSleepTimerStop() {
        sleepTimerTickTask?.cancel()
        sleepTimerTickTask = nil
        sleepTimerTargetDate = nil
        sleepTimerMonotonicDeadline = nil
        sleepTimerPausedRemainingSeconds = nil
        sleepTimerRemainingSeconds = nil
        isSleepTimerTimedActive = false
        sleepTimerEndOfSong = false
        sleepTimerRemainingSongs = nil
        sleepTimerMode = .off
        sleepFadeTriggered = false
        // The fade goes on under the pause. Calling it off first would bring the full loudness back for the last moment.
        engine.pause()
        engine.setStopAtEndOfCurrentTrack(stopAfterCurrentTrack, fadeOutSeconds: 0.25)
        liveRadio?.stop()
        if albumSessionController.isSessionActive {
            albumSessionController.handlePaused()
        }
        isPlaying = false
        playbackStatus = currentTrack == nil ? .stopped : .paused
        syncSleepTimerLiveSnapshot()
        updateSystemNowPlaying(includeArtwork: false, reloadWidget: true)
        Task { @MainActor in
            await persistActiveSavedQueueSnapshotIfNeeded()
        }
    }

    // MARK: - Optional scrobbling

    public func updateScrobbleConfiguration(
        _ configuration: ScrobbleConfiguration,
        listenBrainzServer: String = ListenBrainzClient.baseURL.absoluteString
    ) throws {
        let next = try MobileScrobbleSettings(configuration: configuration, listenBrainzServer: listenBrainzServer).validated()
        if next.activeServices.isEmpty {
            // Revocation takes effect even when the Keychain is temporarily unavailable.
            userDefaults.removeObject(forKey: MobileScrobbleSettings.optInKey)
            configureScrobbles(next)
            try next.persist()
        } else {
            try next.persist()
            userDefaults.set(true, forKey: MobileScrobbleSettings.optInKey)
            configureScrobbles(next)
        }
    }

    public func flushPendingScrobblesNow() async {
        guard scrobbleManager != nil, !syncingScrobbles else { return }
        scheduleScrobbleSync(force: true)
        await scrobbleTask?.value
    }

    private func configureScrobbles(_ settings: MobileScrobbleSettings) {
        scrobbleGeneration &+= 1
        scrobbleTask?.cancel()
        scrobbleTransport?.invalidate()
        scrobbleTransport = nil
        scrobbleManager = nil
        scrobbleSettings = settings
        scrobbleMessage = nil
        scrobbleBaseline = playSessionAccumulatedSeconds
        guard let database else {
            scrobbleMessage = String(localized: "Scrobbling can’t start because your library could not be opened. Close SonoKeep and open it again.")
            return
        }
        if !settings.activeServices.isEmpty {
            let transport = MobileScrobbleTransport(settings: settings)
            scrobbleTransport = transport
            let persistence = ScrobbleQueuePersistence(
                loadAll: { try await database.fetchScrobbleQueue() },
                save: { item in
                    // Do not persist response bodies from external servers.
                    var safe = item
                    if safe.lastError != nil { safe.lastError = String(localized: "Submission failed") }
                    try await database.enqueueScrobble(safe)
                },
                delete: { ids in
                    for id in ids { try await database.deleteScrobbleItem(id: id) }
                }
            )
            scrobbleManager = ScrobbleManager(
                lastFMClient: LastFMClient(httpClient: transport),
                listenBrainzClient: ListenBrainzClient(httpClient: transport),
                configuration: settings.configuration,
                persistence: persistence
            )
        }
        scheduleScrobbleSync(load: true)
    }

    private func checkScrobbleThreshold() {
        guard scrobbleManager != nil, !hasScrobbledCurrentPlay,
              let track = currentTrack, playSessionTrackID == track.id else { return }
        let listened = max(0, playSessionAccumulatedSeconds - scrobbleBaseline)
        guard ScrobbleManager.shouldScrobble(durationSeconds: track.effectiveDurationSeconds,
                                             listenedSeconds: listened) else { return }
        hasScrobbledCurrentPlay = true
        scheduleScrobbleSync(track: track, listened: listened)
    }

    // Serialize submissions across foreground, manual, and threshold events. A manager
    // can suspend between batches, so concurrent flushes could otherwise send duplicates.
    private func scheduleScrobbleSync(load: Bool = false, force: Bool = false,
                                      track: Track? = nil, listened: Double = 0) {
        scrobbleSyncID &+= 1
        let syncID = scrobbleSyncID
        let previous = scrobbleTask
        let manager = scrobbleManager
        let generation = scrobbleGeneration
        let playedAt = Date().addingTimeInterval(-listened)
        syncingScrobbles = manager != nil
        scrobbleTask = Task { @MainActor [weak self, database] in
            await previous?.value
            guard !Task.isCancelled, let self, self.scrobbleGeneration == generation else { return }
            defer {
                if self.scrobbleSyncID == syncID { self.syncingScrobbles = false }
            }
            do {
                guard let manager else {
                    let pending = try await database?.fetchScrobbleQueue() ?? []
                    if !Task.isCancelled { self.pendingScrobbles = pending }
                    return
                }
                if load { try await manager.loadPersistedQueue() }
                guard !Task.isCancelled else { return }
                if let track {
                    await manager.handleTrackPlayback(track: track, listenedSeconds: listened,
                                                      playedAt: playedAt, attemptImmediateFlush: false)
                }
                let queued = await manager.pendingItems()
                guard !Task.isCancelled, self.scrobbleGeneration == generation else { return }
                self.pendingScrobbles = queued
                let result = await manager.flushQueue(forceRetry: force)
                let remaining = await manager.pendingItems()
                guard !Task.isCancelled, self.scrobbleGeneration == generation else { return }
                self.pendingScrobbles = remaining
                self.scrobbleMessage = result.failedCount > 0
                    ? String(localized: "Your plays could not be sent. Check your internet connection and your keys. SonoKeep keeps the plays until they are sent.")
                    : (result.submittedCount > 0 ? String(localized: "Sent \(countText(result.submittedCount, "scrobble")).") : nil)
            } catch {
                if !Task.isCancelled, self.scrobbleGeneration == generation {
                    self.scrobbleMessage = String(localized: "Couldn’t read the scrobble queue.")
                }
            }
        }
    }

    // MARK: - On-Device Play Count & Play History (30s or 50% Threshold)

    private func resetPlaySession(for track: Track?) {
        hasScrobbledCurrentPlay = false
        scrobbleBaseline = 0
        playSessionTrackID = track?.id
        playSessionAccumulatedSeconds = 0.0
        playSessionLastTickWallTime = nil
        playSessionHasRecordedPlay = false
        playSessionIsRecordingThreshold = false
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
                accumulateHearingDose(seconds: delta, now: now)
            }
        }
        playSessionLastTickWallTime = now
        checkScrobbleThreshold()
    }

    /// As on the Mac: the reference level stands for a song at -14 LUFS, and every dB more or less arrives at the ear.
    static func levelAboveTypicalSongDb(track: Track?, replayGainDb: Double?) -> Double {
        let songLUFS = track?.replayGainTrackDb.map { max(-36.0, min(0.0, -18.0 - $0)) } ?? -14.0
        // The loudness was measured on all channels, and the mix to stereo is quieter. ReplayGain gives that back.
        return songLUFS + 14.0 + (replayGainDb ?? 0.0) - SurroundMixLevel.quieterDb(channels: track?.channels ?? 2)
    }

    public func estimatedCurrentSPLdB() -> Double {
        let outputLinear: Double
        if enableSystemIntegration {
            outputLinear = max(0.001, cachedOutputVolume)
        } else {
            outputLinear = max(0.001, nightContourSettings.listeningVolumeLinear)
        }
        let volumeAttenuationDb = max(0.0, -20.0 * log10(outputLinear))
        let spl = nightContourSettings.referenceSPLdB - volumeAttenuationDb + fineDigitalTrimDb
            + Self.levelAboveTypicalSongDb(track: currentTrack, replayGainDb: telemetry.replayGainDB)
        return max(30.0, min(115.0, spl))
    }

    private func cachedDayKey(for date: Date) -> String {
        if date >= cachedDayKeyStart && date < cachedDayKeyEnd && !cachedDayKeyValue.isEmpty {
            return cachedDayKeyValue
        }
        let calendar = Calendar.gregorianHere
        let start = calendar.startOfDay(for: date)
        let end = calendar.date(byAdding: .day, value: 1, to: start) ?? start.addingTimeInterval(86_400)
        let key = HearingDoseMath.dayKey(for: date, calendar: calendar)
        cachedDayKeyStart = start
        cachedDayKeyEnd = end
        cachedDayKeyValue = key
        return key
    }

    private func accumulateHearingDose(seconds: Double, now: Date) {
        guard seconds > 0 else { return }
        let spl = estimatedCurrentSPLdB()
        let todayKey = cachedDayKey(for: now)
        let baseline = (internalTodayHearingDose?.dayKey == todayKey) ? internalTodayHearingDose : nil
        let updated = HearingDoseMath.accumulate(
            existing: baseline,
            addSeconds: seconds,
            atSPLdB: spl,
            now: now
        )
        internalTodayHearingDose = updated
        if metersState.todayHearingDose == nil
            || metersState.todayHearingDose?.dayKey != todayKey
            || now.timeIntervalSince(lastHearingDosePublishDate) >= 1.0 {
            metersState.todayHearingDose = updated
            lastHearingDosePublishDate = now
        }
        pendingHearingDoseSeconds += seconds
        pendingHearingDoseSPLWeightedSeconds += seconds * pow(10.0, spl / 10.0)
        flushPendingHearingDoseIfNeeded(force: false, now: now)
    }

    private func flushPendingHearingDoseIfNeeded(force: Bool, now: Date = Date()) {
        guard pendingHearingDoseSeconds >= (force ? 0.5 : 15.0)
                || (force && pendingHearingDoseSeconds > 0.1) else {
            return
        }
        guard force || now.timeIntervalSince(lastHearingDoseFlushDate) >= 15.0 else {
            return
        }
        let addSeconds = pendingHearingDoseSeconds
        let weightedEnergy = pendingHearingDoseSPLWeightedSeconds
        pendingHearingDoseSeconds = 0.0
        pendingHearingDoseSPLWeightedSeconds = 0.0
        lastHearingDoseFlushDate = now
        let avgEnergy = max(1e-12, weightedEnergy / max(1e-6, addSeconds))
        let equivalentSPL = max(30.0, min(115.0, 10.0 * log10(avgEnergy)))
        guard let database else { return }
        let resetGen = hearingDoseResetGeneration
        let previous = hearingDoseFlushTask
        hearingDoseFlushTask = Task { @MainActor [weak self, database] in
            await previous?.value
            guard let self, self.hearingDoseResetGeneration == resetGen else { return }
            if let persisted = try? await database.recordHearingDoseExposure(
                addSeconds: addSeconds,
                atSPLdB: equivalentSPL,
                now: now
            ) {
                try? await database.deleteSidecarTombstone(
                    entityKind: SidecarMergeEngine.EntityKind.hearingDose,
                    entityID: persisted.dayKey
                )
                guard self.hearingDoseResetGeneration == resetGen else { return }
                self.todayHearingDose = persisted
            }
        }
    }

    private func playThresholdSeconds(for track: Track) -> Double {
        let dur = duration > 0 ? duration : track.effectiveDurationSeconds
        guard dur > 0 else { return 30.0 }
        return min(30.0, max(1.0, dur * 0.5))
    }

    private func checkAndRecordPlayThresholdIfCrossed() async {
        recordPlayIfThresholdCrossed()
        await playWriteTask?.value
    }

    /// Plays are written one after the other. Skipping never waits for it: the library may be busy with an import.
    private func enqueuePlayWrite(_ write: @escaping @MainActor () async -> Void) {
        let previous = playWriteTask
        playWriteTask = Task { @MainActor in
            await previous?.value
            await write()
        }
    }

    private func recordPlayIfThresholdCrossed() {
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
        // Every copy of it in the queue: the next one would tell the library the same number again.
        let copies = queue.indices.filter { queue[$0].id == track.id }
        for place in copies {
            queue[place].playCount = track.playCount + 1
            queue[place].lastPlayed = playedAt
        }

        guard let database else { return }
        let trackID = track.id
        let playCount = track.playCount + 1
        enqueuePlayWrite { [weak self] in
            try? await database.recordPlay(
                trackID: trackID,
                completed: true,
                durationPlayed: listened,
                playedAt: playedAt
            )
            // Surgical O(1) delta notification instead of triggering a full 50k SQLite reload every 30s!
            NotificationCenter.default.post(
                name: .sonoKeepMobileTrackMetadataDidChange,
                object: self,
                userInfo: [
                    MobileTrackDeltaUserInfoKey.trackID: trackID,
                    MobileTrackDeltaUserInfoKey.playCount: playCount,
                    MobileTrackDeltaUserInfoKey.lastPlayed: playedAt
                ]
            )
        }
    }

    private func finalizePlaySessionDurationIfNeeded() {
        recordListeningWallClockTick()
        flushPendingHearingDoseIfNeeded(force: true)
        recordPlayIfThresholdCrossed()
        if playSessionHasRecordedPlay,
           let trackID = playSessionTrackID,
           let playedAt = playSessionRecordedAt,
           let database {
            let listened = playSessionAccumulatedSeconds
            enqueuePlayWrite {
                try? await database.updateLatestPlayDuration(
                    trackID: trackID,
                    playedAt: playedAt,
                    durationPlayed: listened
                )
            }
        }
    }

    // MARK: - DSP & Telemetry Synchronization

    /// Merges active `toneConsoleSettings` (or an explicit draft) onto a base `EQSettings`.
    public func effectiveEQSettings(
        for settings: EQSettings,
        toneConsole: ToneConsoleSettings? = nil
    ) -> EQSettings {
        let resolvedTone = toneConsole ?? toneConsoleSettings
        var effective = settings
        if resolvedTone.isEffectivelyActive {
            let macroBands = ToneConsoleMapper.parametricBands(for: resolvedTone)
            let macroPreamp = ToneConsoleMapper.recommendedPreampDb(for: resolvedTone)
            if !settings.isEnabled {
                // The equalizer itself is switched off, so the tone controls play alone.
                effective.graphicGainsDb = EQSettings.flat.graphicGainsDb
                effective.parametricBands = []
                effective.preampDb = 0
            }
            effective.parametricBands.append(contentsOf: macroBands)
            effective.preampDb = max(-24.0, min(12.0, effective.preampDb + macroPreamp))
            effective.isEnabled = true
        }
        return effective
    }

    /// Whether anything on the Sound page changes the music right now. The button that opens the page shows it.
    var changesSound: Bool {
        let equalizer = !isEQBypassedForCompare
            && (activeEQSettings.isEffectivelyActive || toneConsoleSettings.isEffectivelyActive)
        return equalizer || nightContourSettings.isEffectivelyActive
            || stereoMatrixSettings.isEffectivelyActive || convolutionSettings.isEffectivelyActive
            || fineDigitalTrimDb < -0.05
    }

    /// Previews a live EQ configuration (such as dragging a Mastering EQ node or graphic band)
    /// without persisting or mutating Undo history, while merging active `toneConsoleSettings`
    /// and honoring Compare A/B bypass.
    public func previewActiveRouteEQ(_ settings: EQSettings) {
        var effective = effectiveEQSettings(for: settings)
        if isEQBypassedForCompare { effective = EqualizerDSP.comparisonSettings(for: effective, sampleRate: engine.configuredSampleRateHz) }
        engine.applyEQSettings(effective)
        syncEngineDSPStagesToTelemetry()
    }

    /// Previews a draft `ToneConsoleSettings` against the active route EQ without persisting
    /// to `UserDefaults` during continuous slider drags.
    public func previewToneConsole(_ tone: ToneConsoleSettings) {
        let active = perRouteEQ.settings(for: telemetry.outputRouteKind, deviceName: telemetry.outputRouteName)
        var effective = effectiveEQSettings(for: active, toneConsole: tone)
        if isEQBypassedForCompare { effective = EqualizerDSP.comparisonSettings(for: effective, sampleRate: engine.configuredSampleRateHz) }
        engine.applyEQSettings(effective)
    }

    private func applyActiveRouteEQToEngine() {
        let active = perRouteEQ.settings(for: telemetry.outputRouteKind, deviceName: telemetry.outputRouteName)
        previewActiveRouteEQ(active)
    }

    private func syncEngineDSPStagesToTelemetry() {
        guard !hasPrivateAudition && !engine.isPrivateAuditionActive else { return }
        var next = telemetry
        next.outputSampleRateHz = engine.configuredSampleRateHz
        next.audioSessionSampleRateHz = engine.audioSessionReportedSampleRateHz
        next.activeDSPStages = engine.activeDSPStageLabels()
        next.isUSBDACSampleRateMatching = matchUSBDACSampleRate
        if next != telemetry {
            telemetry = next
        }
    }

    private func syncReplayGainSettingsToEngine() {
        engine.replayGainSettings = replayGainSettings
        guard !hasPrivateAudition && !engine.isPrivateAuditionActive else { return }
        var next = telemetry
        next.replayGainDB = engine.currentFormatSnapshot.replayGainDB
        next.outputSampleRateHz = engine.configuredSampleRateHz
        next.audioSessionSampleRateHz = engine.audioSessionReportedSampleRateHz
        next.activeDSPStages = engine.activeDSPStageLabels()
        next.isUSBDACSampleRateMatching = matchUSBDACSampleRate
        if next != telemetry {
            telemetry = next
        }
    }

    private static func fineTrimRouteKey(kind: AudioOutputRouteKind, deviceName: String) -> String {
        let trimmed = deviceName.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? kind.rawValue : "\(kind.rawValue)::\(trimmed)"
    }

    private static func resolvedFineTrimDb(
        from map: [String: Double],
        kind: AudioOutputRouteKind,
        deviceName: String
    ) -> Double {
        let canonicalKey = fineTrimRouteKey(kind: kind, deviceName: deviceName)
        if let value = map[canonicalKey] {
            return value
        }
        let trimmed = deviceName.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty, let legacyDeviceValue = map[trimmed] {
            return legacyDeviceValue
        }
        return map[kind.rawValue] ?? 0.0
    }

    /// One-time migration moving legacy `MobileNightContourView` UserDefaults keys into
    /// `MobilePlaybackController`'s canonical persistence so there is a single source of truth.
    /// Inspects both `defaults` (App Group suite) and `legacyDefaults` (`UserDefaults.standard` in production)
    /// and removes migrated legacy keys from whichever suite held them.
    private static func migrateLegacyWaveNDefaultsIfNeeded(
        in defaults: UserDefaults,
        legacyDefaults: UserDefaults? = .standard,
        currentRouteKind: AudioOutputRouteKind,
        currentRouteName: String
    ) {
        guard !defaults.bool(forKey: DefaultsKey.didMigrateLegacyWaveNContourDefaults) else { return }

        var sourceSuites: [UserDefaults] = [defaults]
        if let legacyDefaults, legacyDefaults !== defaults {
            sourceSuites.append(legacyDefaults)
        }

        for source in sourceSuites {
            if let legacyContourData = source.data(forKey: DefaultsKey.legacyWaveNNightContour) {
                if defaults.data(forKey: DefaultsKey.nightContourSettings) == nil,
                   let decoded = try? JSONDecoder().decode(NightContourSettings.self, from: legacyContourData),
                   let reencoded = try? JSONEncoder().encode(decoded) {
                    defaults.set(reencoded, forKey: DefaultsKey.nightContourSettings)
                }
                source.removeObject(forKey: DefaultsKey.legacyWaveNNightContour)
            }
        }

        let prefix = DefaultsKey.legacyWaveNFineTrimPrefix
        var trimMap = loadCodable([String: Double].self, from: defaults, key: DefaultsKey.fineDigitalTrimByRoute) ?? [:]
        let trimmedCurrentName = currentRouteName.trimmingCharacters(in: .whitespacesAndNewlines)
        let currentCanonicalKey = fineTrimRouteKey(kind: currentRouteKind, deviceName: currentRouteName)
        var didModifyMap = false

        for source in sourceSuites {
            let legacyTrimKeys = source.dictionaryRepresentation().keys.filter { $0.hasPrefix(prefix) }
            guard !legacyTrimKeys.isEmpty else { continue }
            for key in legacyTrimKeys {
                let rawRoute = String(key.dropFirst(prefix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
                let clamped = max(-24.0, min(0.0, source.double(forKey: key)))
                source.removeObject(forKey: key)
                guard !rawRoute.isEmpty else { continue }

                if !trimmedCurrentName.isEmpty && rawRoute == trimmedCurrentName {
                    if trimMap[currentCanonicalKey] == nil {
                        trimMap[currentCanonicalKey] = clamped
                        didModifyMap = true
                    }
                } else if trimMap[rawRoute] == nil {
                    trimMap[rawRoute] = clamped
                    didModifyMap = true
                }
            }
        }

        if didModifyMap, let data = try? JSONEncoder().encode(trimMap) {
            defaults.set(data, forKey: DefaultsKey.fineDigitalTrimByRoute)
        }

        defaults.set(true, forKey: DefaultsKey.didMigrateLegacyWaveNContourDefaults)
    }

    private func syncEQBypassToSharedGroup() {
        UserDefaults(suiteName: MobileAppGroup.identifier)?.set(
            isEQBypassedForCompare,
            forKey: DefaultsKey.eqBypassedGroupKey
        )
        if enableSystemIntegration {
            if #available(iOS 18.0, *) {
                ControlCenter.shared.reloadAllControls()
            }
        }
    }

    private func syncSleepTimerLiveSnapshot() {
        let groupDefaults = UserDefaults(suiteName: MobileAppGroup.identifier)
        if let songs = sleepTimerRemainingSongs, songs > 0 {
            let snap = MobileSleepTimerLiveSnapshot(
                modeRawValue: "songs",
                targetDate: nil,
                remainingSongs: songs
            )
            activeSleepTimerBadgeKey = snap.badgeKey
            if let data = try? JSONEncoder().encode(snap) {
                groupDefaults?.set(data, forKey: MobileSleepTimerLiveSnapshot.defaultsKey)
            }
        } else if sleepTimerMode != .off {
            let snap = MobileSleepTimerLiveSnapshot(
                modeRawValue: sleepTimerMode.rawValue,
                targetDate: sleepTimerTargetDate,
                remainingSongs: nil
            )
            activeSleepTimerBadgeKey = snap.badgeKey
            if let data = try? JSONEncoder().encode(snap) {
                groupDefaults?.set(data, forKey: MobileSleepTimerLiveSnapshot.defaultsKey)
            }
        } else {
            activeSleepTimerBadgeKey = nil
            groupDefaults?.removeObject(forKey: MobileSleepTimerLiveSnapshot.defaultsKey)
        }
    }

    private func publishControlQueuesToSharedGroup() {
        let entries = savedQueues.map { saved in
            MobileControlTargetEntry(
                id: saved.id.uuidString,
                kind: "savedQueue",
                title: saved.name,
                subtitle: countText(saved.trackIDs.count, "song")
            )
        }
        let url = MobileAppGroup.containerURL.appendingPathComponent("control-queues.json", isDirectory: false)
        MobilePlaybackPersistenceQueue.queue.async {
            if let data = try? JSONEncoder().encode(entries) {
                try? data.write(to: url, options: .atomic)
            }
        }
    }

    private func applyFormatSnapshotToTelemetry(
        _ snapshot: MobileEngineFormatSnapshot,
        fallbackTrack: Track
    ) {
        guard !hasPrivateAudition && !engine.isPrivateAuditionActive else { return }
        var next = telemetry
        next.codecName = snapshot.codecName.isEmpty ? fallbackTrack.format.displayName : snapshot.codecName
        next.bitDepth = snapshot.bitDepth > 0 ? snapshot.bitDepth : (fallbackTrack.storedBitDepth ?? 0)
        next.sampleRateHz = snapshot.sampleRateHz > 0 ? snapshot.sampleRateHz : fallbackTrack.sampleRate
        next.channels = max(1, snapshot.channels)
        next.outputRouteKind = engine.currentRouteKind
        next.outputRouteName = engine.currentRouteName
        next.outputSampleRateHz = snapshot.outputSampleRateHz
        next.audioSessionSampleRateHz = snapshot.audioSessionSampleRateHz
        next.replayGainDB = snapshot.replayGainDB
        next.decodedSampleRateHz = snapshot.decodedSampleRateHz
        next.isFloatingPoint = snapshot.isFloatingPoint
        next.isLosslessSource = fallbackTrack.isLosslessSource
        next.isDSDSource = snapshot.isDSDSource || fallbackTrack.format == .dsf || fallbackTrack.format == .dff
        next.dsdRateLabel = snapshot.dsdRateLabel
        next.activeDSPStages = snapshot.activeDSPStages
        next.isUSBDACSampleRateMatching = matchUSBDACSampleRate
        if next != telemetry {
            telemetry = next
        }
    }

    /// A song from a list on screen does not know that it was measured meanwhile, and was played without levelling.
    private func withMeasuredLoudness(_ track: Track) -> Track {
        guard track.replayGainTrackDb == nil, let measured = measuredLoudness[track.id],
              track.dateModified <= measured.at else { return track }
        var levelled = track
        levelled.replayGainTrackDb = measured.gain
        levelled.replayGainTrackPeak = measured.peak
        return levelled
    }

    func applyComputedLoudness(trackID: UUID, result: ReplayGainResult) {
        measuredLoudness[trackID] = (result.trackGainDb, result.trackPeak, Date())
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
        // The player has its own copy of the song that follows.
        if currentTrack?.id != trackID, nextTrackCandidate()?.id == trackID { refreshPreloadedNextTrack() }
    }

    // MARK: - Artwork Downscaling, Subtle Color Tint & Local Lyrics

    /// A song of a list comes without its lyrics. The library has them, also those that were typed, imported or synced and
    /// are not in the file. Once someone changed or cleared them here, or cleared them on the Mac, the file has no say any more.
    nonisolated private static func lyrics(of track: Track, at file: URL, in database: LibraryDatabase?) async -> LyricsData {
        func text(_ value: String?) -> String? {
            value?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false ? value : nil
        }
        var song = track
        if let database, let kept = try? await database.fetchLyrics(trackID: track.id) {
            let plain = text(kept.plain)
            let synced = text(kept.syncedLRC)
            if plain != nil || synced != nil {
                song.lyricsPlain = plain
                song.lyricsSyncedLRC = synced
                if track.userEditedFields.contains(TrackMetadataField.lyrics.rawValue) {
                    return LyricsManager.untimedAsPlain(LyricsData(plainText: plain, syncedLRC: synced))
                }
            } else if track.userEditedFields.contains(TrackMetadataField.lyrics.rawValue) || track.hasLegacyMetadataGuard,
                      !track.hasLyrics { // Cleared here or on the Mac.
                return LyricsData()
            }
        }
        return await FileReading.run { [song] in LyricsManager.loadLyrics(for: file, track: song) }
    }

    private func loadArtworkAndLyricsAsync(for track: Track) {
        let inBackground = isAppInBackground
        // Nil for a cover that was removed: the file still has it, and it must not come back from there.
        let coverPath = track.artworkFallbackFilePath
        let sameTrack = (lastLoadedLyricsTrackID == track.id)
        if !sameTrack {
            currentLyrics = LyricsData()
            parsedSyncedLyrics = []
            lastLoadedLyricsTrackID = track.id
        }
        let sameArtworkHash = (!inBackground && track.artworkHash != nil && track.artworkHash == loadedArtworkHash && currentArtworkImage != nil)
        if !sameArtworkHash {
            if inBackground {
                currentArtworkImage = nil
            } else {
                // A cover that a list or the mini player already drew stands in until the full-size one is ready.
                currentArtworkImage = [600, 300, 160, 96].lazy.compactMap {
                    MobileArtworkCache.shared.cachedImage(forHash: track.artworkHash, trackFilePath: coverPath, maxPixelSize: $0)
                }.first
            }
            // Coming back to the app only brings back the picture. Its colours are still right and must not flicker.
            if (track.artworkHash == nil && !sameTrack) || track.artworkHash != colouredArtworkHash {
                artworkSeed = nil
                currentArtworkTintColor = nil
                currentWidgetArtworkPath = nil
                colouredArtworkHash = nil
            }
            loadedArtworkHash = nil
        }
        engine.telemetryTap.requestFlush()
        assetLoadTask?.cancel()
        let trackID = track.id
        let fileURL = URL(fileURLWithPath: track.filePath)
        let artworkHash = track.artworkHash
        let db = self.database
        let accessResolver = self.engine.securityScopedAccessResolver
        let hideLockScreenArtwork = self.hideTrackTitleOnLockScreen

        // Embedded and sidecar .lrc/.txt lyrics, read off the main thread without any network. They stay ready
        // even across background track changes so unlocking never flashes missing lyrics.
        lyricsLoadTask?.cancel()
        lyricsLoadTask = Task { [weak self] in
            let (lyricsData, syncedLines) = await Task.detached(priority: .userInitiated) { () -> (LyricsData, [SyncedLyricLine]) in
                let lease = accessResolver?(fileURL.path)
                defer { lease?() }
                let loaded = await Self.lyrics(of: track, at: fileURL, in: db)
                guard let lrc = loaded.syncedLRC, !lrc.isEmpty else { return (loaded, []) }
                return (loaded, LyricsManager.parseLRC(lrc).lines)
            }.value
            guard !Task.isCancelled, let self, self.currentTrack?.id == trackID else { return }
            self.currentLyrics = lyricsData
            self.parsedSyncedLyrics = syncedLines
        }

        assetLoadTask = Task { [weak self] in
            // Load artwork through the unified MobileArtworkCache (.img + thumb_<hash>_<px>.jpg)
            // instead of bypassing disk cache with mismatched `.jpg` filenames.
            let artworkCache = MobileArtworkCache.shared
            if let db { artworkCache.configure(database: db) }

            // Show the cover first in foreground. In background, decode transiently for Lock Screen JPEG
            // and tint fallback without retaining the large UI image on the controller.
            let uiImage = await artworkCache.loadImage(
                artworkHash: artworkHash,
                trackFilePath: coverPath,
                maxPixelSize: 600
            )
            guard !Task.isCancelled else { return }
            if !inBackground {
                await MainActor.run { [weak self] in
                    guard let self, self.currentTrack?.id == trackID, !self.isAppInBackground else { return }
                    self.currentArtworkImage = uiImage
                }
            }

            let rawArtData = await artworkCache.loadOriginalData(
                artworkHash: artworkHash,
                trackFilePath: coverPath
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

            let dominantUIColor = await artworkCache.dominantTint(
                artworkHash: artworkHash,
                trackFilePath: coverPath
            )
            let tintColor: Color? = dominantUIColor.map { Color(uiColor: $0) }
                ?? uiImage.flatMap { Self.extractSubtleTintColor(from: $0) }

            guard !Task.isCancelled else { return }
            await MainActor.run { [weak self] in
                guard let self, self.currentTrack?.id == trackID else { return }
                self.artworkSeed = seed
                if !self.isAppInBackground {
                    self.currentArtworkImage = uiImage
                    self.loadedArtworkHash = artworkHash
                }
                self.currentArtworkTintColor = tintColor
                self.colouredArtworkHash = artworkHash
            }

            async let widgetPathTask: String? = hideLockScreenArtwork
                ? nil
                : artworkCache.ensureWidgetThumbnailPath(
                    artworkHash: artworkHash,
                    trackFilePath: coverPath,
                    maxPixelSize: 300
                )

            let lockScreenData: Data? = hideLockScreenArtwork
                ? nil
                : await Task.detached(priority: .utility) {
                    uiImage?.jpegData(compressionQuality: 0.82)
                }.value
            let widgetFilePath = await widgetPathTask

            guard !Task.isCancelled else { return }
            await MainActor.run { [weak self] in
                guard let self, self.currentTrack?.id == trackID else { return }
                if !self.isAppInBackground {
                    self.currentArtworkImage = uiImage
                    self.loadedArtworkHash = artworkHash
                }
                self.currentWidgetArtworkPath = widgetFilePath
                self.updateSystemNowPlaying(
                    includeArtwork: !hideLockScreenArtwork,
                    artworkData: lockScreenData,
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
            guard let self, self.liveRadio?.answer(.play) != true else { return }
            guard self.currentTrack != nil else { return self.playWhatWasThere() }
            self.resumePlayback()
        }
        nowPlayingController.onPause = { [weak self] in
            guard let self, self.liveRadio?.answer(.pause) != true else { return }
            self.pausePlayback()
        }
        nowPlayingController.onTogglePlayPause = { [weak self] in
            guard let self, self.liveRadio?.answer(.toggle) != true else { return }
            guard self.currentTrack != nil else { return self.playWhatWasThere() }
            self.togglePlayPause()
        }
        nowPlayingController.onStop = { [weak self] in
            guard let self, self.liveRadio?.answer(.stop) != true else { return }
            self.stopPlayback()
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
            guard !self.albumSessionController.isSessionActive else {
                self.updateSystemNowPlaying(includeArtwork: false, reloadWidget: false)
                return
            }
            self.repeatMode = mode
            self.refreshPreloadedNextTrack()
        }
        nowPlayingController.onBookmark = { [weak self] in
            Task { @MainActor in
                await self?.addBookmark()
            }
        }
        nowPlayingController.setSkipIntervalCommandsEnabled(
            useSkipIntervalOnLockScreen,
            intervalSeconds: lockScreenSkipIntervalSeconds
        )
        nowPlayingController.activate()
    }

    /// Headphone buttons can start the app without showing it. The press then comes before the last queue is back.
    private func playWhatWasThere() {
        Task { @MainActor in
            await restoreLastSessionIfNeeded()
            if !isPlaying { togglePlayPause() }
        }
    }

    /// Called by the radio when it starts, stops or announces another song.
    static func widgetSnapshot(
        station: String, announced: (artist: String, title: String)?, isOn: Bool, isPrivate: Bool,
        accent: String, skin: String, savedQueue: String?
    ) -> WidgetNowPlayingSnapshot {
        let title = announced?.title ?? station
        let artist = announced.map { $0.artist.isEmpty ? station : $0.artist } ?? ""
        return WidgetNowPlayingSnapshot(
            trackID: nil,
            title: isPrivate ? "SonoKeep" : title,
            artist: isPrivate ? "" : artist,
            album: "",
            isPlaying: isOn,
            isLoved: false,
            formatSummary: "",
            artworkFilePath: nil,
            accentRawValue: accent,
            widgetSkinRawValue: skin,
            elapsedSeconds: 0,
            durationSeconds: 0,
            playbackRate: 1.0,
            activeSavedQueueName: savedQueue,
            hideTrackTitleOnLockScreen: isPrivate,
            updatedAt: Date()
        )
    }

    func liveRadioDidChange() {
        if liveRadio?.isOn == true {
            resumeSleepTimerCountdownIfNeeded()
        } else if !isPlaying {
            pauseSleepTimerCountdownIfNeeded()
        }
        updateSystemNowPlaying(includeArtwork: false, reloadWidget: true)
    }

    private nonisolated static func reloadWidgets() {
        WidgetCenter.shared.reloadAllTimelines()
        if #available(iOS 18.0, *) {
            ControlCenter.shared.reloadAllControls()
        }
    }

    /// Several changes come within a moment, such as "loading" and "playing". The last one has to arrive too.
    private func reloadWidgetsSoon() {
        guard widgetReloadTask == nil else { return }
        widgetReloadTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(450))
            guard let self else { return }
            self.widgetReloadTask = nil
            self.lastWidgetReloadDate = Date()
            MobilePlaybackPersistenceQueue.queue.async { Self.reloadWidgets() }
        }
    }

    private func updateSystemNowPlaying(
        includeArtwork: Bool,
        artworkData: Data? = nil,
        reloadWidget: Bool
    ) {
        if enableSystemIntegration, let radio = liveRadio?.player, let station = radio.systemStation {
            let song = hideTrackTitleOnLockScreen ? nil : radio.announcedSong
            nowPlayingController.showLiveStation(
                hideTrackTitleOnLockScreen ? "SonoKeep" : station.name,
                title: song?.title ?? "", artist: song?.artist ?? "", isPlaying: radio.isOn
            )
        } else if enableSystemIntegration {
            // While the next song opens, the button shows what the listener asked for and doesn't jump to Play and back.
            let shownStatus = playbackStatus == .loading && isPlaying ? PlaybackStatus.playing : playbackStatus
            nowPlayingController.updateNowPlaying(
                track: hideTrackTitleOnLockScreen && currentTrack != nil ? privateNowPlayingTrack : currentTrack,
                status: shownStatus,
                elapsedSeconds: currentTime,
                durationSeconds: duration,
                artworkData: includeArtwork && !hideTrackTitleOnLockScreen ? artworkData : nil,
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
        let widgetQueue = activeSavedQueueID.flatMap { id in
            savedQueues.first(where: { $0.id == id })
        } ?? savedQueues.first
        let activeQueueName = hideTrackTitleOnLockScreen ? nil : widgetQueue?.name
        let snapshot: WidgetNowPlayingSnapshot
        if let radio = liveRadio?.player, let station = radio.systemStation {
            // The widget's button means the station now, so the widget shows it and not the song paused before it.
            snapshot = Self.widgetSnapshot(
                station: station.name, announced: radio.announcedSong, isOn: radio.isOn, isPrivate: hideTrackTitleOnLockScreen,
                accent: accentRaw, skin: widgetSkinRaw, savedQueue: activeQueueName
            )
        } else if let track = currentTrack {
            snapshot = WidgetNowPlayingSnapshot(
                trackID: track.id,
                title: hideTrackTitleOnLockScreen ? "SonoKeep" : track.displayTitle,
                artist: hideTrackTitleOnLockScreen ? "" : (track.artistDisplay.isEmpty ? String(localized: "Unknown Artist") : track.artistDisplay),
                album: hideTrackTitleOnLockScreen ? "" : track.album,
                isPlaying: isPlaying,
                isLoved: isCurrentTrackLoved,
                formatSummary: hideTrackTitleOnLockScreen ? "" : telemetry.formattedBadge,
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
                title: String(localized: "Not Playing"),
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
        var shouldReloadWidget = false
        if enableSystemIntegration && reloadWidget {
            let sinceLast = Date().timeIntervalSince(lastWidgetReloadDate)
            if sinceLast >= 0.4 {
                lastWidgetReloadDate = Date()
                shouldReloadWidget = true
            } else {
                reloadWidgetsSoon()
            }
        }

        snapshot.save(activeSavedQueueID: widgetQueue?.id) {
            guard shouldReloadWidget else { return }
            Self.reloadWidgets()
        }

        if enableSystemIntegration {
            syncLiveActivity(accentRawValue: accentRaw)
        }

        NotificationCenter.default.post(name: .sonoKeepMobilePlaybackStateDidChange, object: self)
    }

    private func syncLiveActivity(accentRawValue: String? = nil) {
        guard enableSystemIntegration else { return }
        let resolvedAccent: String
        if let accentRawValue {
            resolvedAccent = accentRawValue
        } else {
            let groupDefaults = UserDefaults(suiteName: MobileAppGroup.identifier)
            resolvedAccent = groupDefaults?.string(forKey: DefaultsKey.activeAccentRawValue)
                ?? userDefaults.string(forKey: DefaultsKey.activeAccentRawValue)
                ?? SKAccentColor.system.rawValue
        }
        // While a station is on, the Lock Screen shows it by itself. A card with the song paused before it would be wrong,
        // because its buttons mean the station.
        let isStationOn = liveRadio?.player.systemStation != nil
        MobileLiveActivityCoordinator.shared.sync(
            track: isStationOn ? nil : currentTrack,
            isPlaying: isPlaying,
            elapsedSeconds: currentTime,
            durationSeconds: duration,
            formatBadge: telemetry.formattedBadge,
            accentRawValue: resolvedAccent,
            artworkFilePath: currentWidgetArtworkPath,
            playbackRate: playbackRate,
            isLoved: isCurrentTrackLoved,
            hideTrackTitleOnLockScreen: hideTrackTitleOnLockScreen,
            sessionSideLabel: albumSessionController.sessionSideLabel,
            sideRemainingSeconds: albumSessionController.sideRemainingSeconds,
            sleepTimerBadgeKey: activeSleepTimerBadgeKey
        )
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
                // Keep the cover while it is on screen. Coming back to the app loads it again.
                guard UIApplication.shared.applicationState == .background else { return }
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

        let dayChange = nc.addObserver(
            forName: UIApplication.significantTimeChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.cachedDayKeyStart = .distantPast
                self.cachedDayKeyEnd = .distantPast
                self.cachedDayKeyValue = ""
            }
        }

        lifecycleObservers = [bg, fg, mem, cmd, dayChange]
        attachOutputVolumeObserver()
    }

    private func attachOutputVolumeObserver() {
        outputVolumeObservation?.invalidate()
        outputVolumeObservation = nil
        let audioSession = AVAudioSession.sharedInstance()
        cachedOutputVolume = max(0.001, min(1.0, Double(audioSession.outputVolume)))
        outputVolumeObservation = audioSession.observe(\.outputVolume, options: [.new]) { [weak self] session, _ in
            let volume = Double(session.outputVolume)
            Task { @MainActor [weak self] in
                guard let self else { return }
                let clampedLinear = max(0.001, min(1.0, volume))
                self.cachedOutputVolume = clampedLinear
                if self.nightContourSettings.isEnabled {
                    if abs(self.nightContourSettings.listeningVolumeLinear - clampedLinear) > 0.015 {
                        self.nightContourSettings.listeningVolumeLinear = clampedLinear
                    }
                }
                if self.pauseOnVolumeZero && volume <= 0.001 && self.isPlaying {
                    self.pausePlayback()
                }
            }
        }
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
        persistImplicitSession()
        persistSavedQueueTask?.cancel()
        persistSavedQueueTask = Task { @MainActor [weak self] in
            await self?.persistActiveSavedQueueSnapshotIfNeeded()
        }
    }

    /// Another queue is about to play. The place in the saved one is noted now and written without holding up the music.
    private func storeSavedQueuePlaceBeforeLeaving() {
        guard let saved = activeSavedQueueSnapshot() else { return }
        persistSavedQueueTask?.cancel()
        if let index = savedQueues.firstIndex(where: { $0.id == saved.id }) { savedQueues[index] = saved }
        let previous = savedQueueWriteTask
        savedQueueWriteTask = Task { @MainActor [weak self] in
            await previous?.value
            await self?.storeSavedQueueSnapshot(saved)
        }
    }

    private func persistActiveSavedQueueSnapshotIfNeeded() async {
        // An older place that still waits to be written must not come after this one.
        await savedQueueWriteTask?.value
        guard !Task.isCancelled, let saved = activeSavedQueueSnapshot() else { return }
        await storeSavedQueueSnapshot(saved)
    }

    private func activeSavedQueueSnapshot() -> SavedQueue? {
        guard let activeID = activeSavedQueueID,
              !queue.isEmpty,
              var saved = savedQueues.first(where: { $0.id == activeID }) else {
            return nil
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
            shuffleMode: shuffleMode,
            forSavedQueueID: activeID
        )
        if database == nil { inMemorySavedTracks[activeID] = queue }
        return saved
    }

    private func storeSavedQueueSnapshot(_ saved: SavedQueue) async {
        if let database {
            do {
                _ = try await database.updateSavedQueuePlayback(saved)
                guard !Task.isCancelled else { return }
                // This also notices when the saved queue is gone, and takes its name off the page.
                await refreshSavedQueues()
            } catch {
                if !Task.isCancelled { queueError = String(localized: "Couldn’t save your place in this queue.") }
            }
        } else if let idx = savedQueues.firstIndex(where: { $0.id == saved.id }) {
            savedQueues[idx] = saved
        }
    }
}

// Keep each read/modify/write on the database actor without a suspension between the checks and write.
private extension LibraryDatabase {
    func appendQueueOccurrence(_ trackID: UUID, to id: UUID, expected: [UUID]) throws -> SavedQueue? {
        guard var target = try fetchSavedQueue(id: id), target.trackIDs == expected else { return nil }
        target.trackIDs.append(trackID)
        target.updatedAt = Date()
        try upsertSavedQueue(target)
        return target
    }

    func removeAppendedOccurrence(_ trackID: UUID, from original: SavedQueue) throws -> Bool {
        guard var target = try fetchSavedQueue(id: original.id),
              target.trackIDs.starts(with: original.trackIDs + [trackID]) else { return false }
        let index = original.trackIDs.count
        target.trackIDs.remove(at: index)
        if target.currentIndex > index {
            target.currentIndex -= 1
        } else if target.currentIndex == index {
            target.currentIndex = min(index, max(0, target.trackIDs.count - 1))
            target.currentPositionSeconds = 0
        }
        target.updatedAt = Date()
        try upsertSavedQueue(target)
        return true
    }
}

/// Only the opt-in flag is stored in preferences. The server and its credentials
/// are stored together in one device-bound Keychain entry.
struct MobileScrobbleSettings: Codable, Equatable, Sendable {
    static let optInKey = "audio.sonokeep.mobile.scrobbling.enabled.v1"
    var configuration = ScrobbleConfiguration()
    var listenBrainzServer = ListenBrainzClient.baseURL.absoluteString

    var activeServices: [ScrobbleServiceKind] {
        var services: [ScrobbleServiceKind] = []
        if configuration.isListenBrainzReady, listenBrainzEndpoint != nil { services.append(.listenBrainz) }
        if configuration.isLastFMReady { services.append(.lastFM) }
        return services
    }

    var listenBrainzEndpoint: URL? {
        guard let url = URL(string: listenBrainzServer), url.scheme?.lowercased() == "https",
              let host = url.host, !host.isEmpty, url.user == nil, url.password == nil,
              url.query == nil, url.fragment == nil else { return nil }
        let base = url.lastPathComponent == "1" ? url : url.appendingPathComponent("1")
        return base.appendingPathComponent("submit-listens")
    }

    enum ConfigurationError: LocalizedError {
        case server, lastFM, listenBrainz, keychain
        var errorDescription: String? {
            switch self {
            case .server: String(localized: "Enter only the address of your ListenBrainz server. It has to begin with https://.")
            case .lastFM: String(localized: "Enter your Last.fm API key, API secret and session key.")
            case .listenBrainz: String(localized: "Enter your ListenBrainz user token.")
            case .keychain: String(localized: "Couldn’t save credentials in Keychain. Unlock your device and try again.")
            }
        }
    }

    func validated() throws -> Self {
        var copy = self
        let trim = CharacterSet.whitespacesAndNewlines
        if configuration.listenBrainzEnabled {
            copy.listenBrainzServer = listenBrainzServer.trimmingCharacters(in: trim)
            guard copy.listenBrainzEndpoint != nil else { throw ConfigurationError.server }
            guard configuration.isListenBrainzReady else { throw ConfigurationError.listenBrainz }
            copy.configuration.listenBrainzToken = configuration.listenBrainzToken.trimmingCharacters(in: trim)
        } else {
            copy.configuration.listenBrainzToken = ""
            copy.listenBrainzServer = ListenBrainzClient.baseURL.absoluteString
        }
        if configuration.lastFMEnabled {
            guard configuration.isLastFMReady else { throw ConfigurationError.lastFM }
            copy.configuration.lastFMAPIKey = configuration.lastFMAPIKey.trimmingCharacters(in: trim)
            copy.configuration.lastFMAPISecret = configuration.lastFMAPISecret.trimmingCharacters(in: trim)
            copy.configuration.lastFMSessionKey = configuration.lastFMSessionKey.trimmingCharacters(in: trim)
        } else {
            copy.configuration.lastFMAPIKey = ""
            copy.configuration.lastFMAPISecret = ""
            copy.configuration.lastFMSessionKey = ""
        }
        return copy
    }

    private static var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "audio.sonokeep.mobile.scrobbling",
         kSecAttrAccount as String: "services"]
    }

    static func restore(from defaults: UserDefaults) -> Self {
        guard defaults.bool(forKey: optInKey) else { return Self() }
        var request = query
        request[kSecReturnData as String] = true
        request[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        guard SecItemCopyMatching(request as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data,
              let settings = try? JSONDecoder().decode(Self.self, from: data).validated() else { return Self() }
        return settings
    }

    func persist() throws {
        if activeServices.isEmpty {
            let status = SecItemDelete(Self.query as CFDictionary)
            guard status == errSecSuccess || status == errSecItemNotFound else { throw ConfigurationError.keychain }
            return
        }
        let attributes: [String: Any] = [
            kSecValueData as String: try JSONEncoder().encode(self),
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        ]
        var status = SecItemUpdate(Self.query as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            let item = Self.query.merging(attributes) { _, new in new }
            status = SecItemAdd(item as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw ConfigurationError.keychain }
    }
}

private final class ScrobbleRedirectPolicy: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

/// The shared ListenBrainz client targets its public API. Rewrite only its submission
/// endpoint and refuse redirects so a custom server cannot forward the token.
@MainActor
private final class MobileScrobbleTransport: HTTPClientProtocol {
    nonisolated let session: URLSession
    private var revoked = false
    private let lastFM: Bool
    private let listenBrainz: URL?

    init(settings: MobileScrobbleSettings) {
        lastFM = settings.configuration.isLastFMReady
        listenBrainz = settings.configuration.isListenBrainzReady ? settings.listenBrainzEndpoint : nil
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.urlCache = nil
        session = URLSession(configuration: config, delegate: ScrobbleRedirectPolicy(), delegateQueue: nil)
    }

    func invalidate() {
        revoked = true
        session.invalidateAndCancel()
    }

    func send(_ request: URLRequest) async throws -> HTTPResponse {
        try Task.checkCancellation()
        guard !revoked else { throw CancellationError() }
        var outgoing = request
        if let listenBrainz, request.url == ListenBrainzClient.baseURL.appendingPathComponent("submit-listens") {
            outgoing.url = listenBrainz
        } else if !lastFM || request.url != LastFMClient.endpointURL {
            throw URLError(.unsupportedURL)
        }
        return try await URLSessionHTTPClient(session: session).send(outgoing)
    }
}

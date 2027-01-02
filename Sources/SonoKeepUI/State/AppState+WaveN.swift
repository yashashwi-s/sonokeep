import AppKit
import Combine
import CryptoKit
import Foundation
import SwiftUI
import UniformTypeIdentifiers
import SonoKeepCore
import SonoKeepMetadata
import SonoKeepAudio
import SonoKeepIntegrations
import SonoKeepSync

// MARK: - Copy Track Info Formats (Desktop Power Gem)

public enum TrackCopyFormat: String, CaseIterable, Identifiable, Sendable {
    case artistTitleSpec
    case markdownTracklist
    case tabSeparated

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .artistTitleSpec: return String(localized: "Artist – Title [Format · DR]")
        case .markdownTracklist: return String(localized: "Markdown Tracklist")
        case .tabSeparated: return String(localized: "Tab-Separated")
        }
    }
}

/// The Mac's outputs as they were at most a second ago.
struct RecentOutputs {
    private var outputs: [AudioDeviceInfo] = []
    private var readAt: TimeInterval?

    mutating func list(
        fresh: Bool = false, now: TimeInterval = ProcessInfo.processInfo.systemUptime, read: () -> [AudioDeviceInfo]
    ) -> [AudioDeviceInfo] {
        if !fresh, let readAt, now - readAt < 1 { return outputs }
        outputs = read()
        readAt = now
        return outputs
    }
}

// MARK: - Wave N: Mac Desktop Power Scoop, Tiny Delighters & Reference Instruments

@MainActor
public extension AppState {

    // MARK: - Persistence Keys

    private enum WaveNDefaultsKey {
        static let preventIdleSleep = "sonokeep.waveN.preventIdleSleepDuringPlayback"
        static let cursorFollowsPlayback = "sonokeep.waveN.cursorFollowsPlayback"
        static let playbackFollowsCursor = "sonokeep.waveN.playbackFollowsCursor"
        static let autoSkipLowRatedInShuffle = "sonokeep.waveN.autoSkipLowRatedInShuffle"
        static let keepPlayingInMenuBarOnClose = "sonokeep.waveN.keepPlayingInMenuBarOnClose"
        static let nightContourJSON = "sonokeep.waveN.nightContourSettings"
        static let toneConsoleJSON = "sonokeep.waveN.toneConsoleSettings"
        static let fineDigitalTrimDb = "sonokeep.waveN.fineDigitalTrimDb"
        static let fineDigitalTrimByDeviceJSON = "sonokeep.waveN.fineDigitalTrimByDevice"
        static let travelVaultPolicyJSON = "sonokeep.waveN.travelVaultPolicy"
        static let earMatchPinsJSON = "sonokeep.waveN.earMatchNotchPins"
        /// `[preamp before Tone Console, preamp Tone Console set]`
        static let toneConsolePreampPair = "sonokeep.waveN.toneConsolePreampPair"
    }

    // MARK: - Bootstrap & Library Switch Lifecycle

    func loadWaveNPreferencesAndState() async {
        guard !isSecondaryWindow else { return }
        let defaults = UserDefaults.standard

        if defaults.object(forKey: WaveNDefaultsKey.preventIdleSleep) != nil {
            preventIdleSleepDuringPlayback = defaults.bool(forKey: WaveNDefaultsKey.preventIdleSleep)
        }
        if defaults.object(forKey: WaveNDefaultsKey.cursorFollowsPlayback) != nil {
            cursorFollowsPlayback = defaults.bool(forKey: WaveNDefaultsKey.cursorFollowsPlayback)
        }
        if defaults.object(forKey: WaveNDefaultsKey.playbackFollowsCursor) != nil {
            playbackFollowsCursor = defaults.bool(forKey: WaveNDefaultsKey.playbackFollowsCursor)
        }
        if defaults.object(forKey: WaveNDefaultsKey.autoSkipLowRatedInShuffle) != nil {
            autoSkipLowRatedInShuffle = defaults.bool(forKey: WaveNDefaultsKey.autoSkipLowRatedInShuffle)
        }
        if defaults.object(forKey: WaveNDefaultsKey.keepPlayingInMenuBarOnClose) != nil {
            keepPlayingInMenuBarOnClose = defaults.bool(forKey: WaveNDefaultsKey.keepPlayingInMenuBarOnClose)
        }
        if let data = defaults.data(forKey: WaveNDefaultsKey.nightContourJSON),
           let decoded = try? JSONDecoder().decode(NightContourSettings.self, from: data) {
            nightContourSettings = decoded
        }
        if let data = defaults.data(forKey: WaveNDefaultsKey.toneConsoleJSON),
           let decoded = try? JSONDecoder().decode(ToneConsoleSettings.self, from: data) {
            toneConsoleSettings = decoded
        }
        if defaults.object(forKey: WaveNDefaultsKey.fineDigitalTrimDb) != nil {
            let stored = defaults.double(forKey: WaveNDefaultsKey.fineDigitalTrimDb)
            fineDigitalTrimDb = stored.isFinite ? max(-24.0, min(0.0, stored)) : 0.0
        }
        if let data = defaults.data(forKey: WaveNDefaultsKey.travelVaultPolicyJSON),
           let decoded = try? JSONDecoder().decode(TravelVaultBudgetPolicy.self, from: data) {
            travelVaultPolicy = decoded
        }
        if let data = defaults.data(forKey: WaveNDefaultsKey.earMatchPinsJSON),
           let decoded = try? JSONDecoder().decode([EarMatchNotchPin].self, from: data) {
            earMatchNotchPins = decoded
        }

        applyWaveNPreferencesToEngine()
        await refreshWaveNDatabaseState()
    }

    func applyWaveNPreferencesToEngine() {
        guard !isSecondaryWindow else { return }
        syncNightContourInputsToEngine()
        if abs(playbackEngine.fineDigitalTrimDb - fineDigitalTrimDb) > 1e-4 {
            playbackEngine.fineDigitalTrimDb = fineDigitalTrimDb
        }
        let metrics = playbackEngine.clippingMetrics
        if playbackProgress.clippingMetrics != metrics {
            playbackProgress.clippingMetrics = metrics
        }
        if clippingMetrics != metrics {
            clippingMetrics = metrics
        }
    }

    func refreshWaveNDatabaseState() async {
        guard !isSecondaryWindow else { return }
        let expectedGen = waveNLibraryGeneration
        let db = database
        let expectedDBID = ObjectIdentifier(db)
        let todayKey = HearingDoseMath.dayKey(for: Date())
        let loadedDose = try? await db.fetchHearingDoseDaily(dayKey: todayKey)
        guard !Task.isCancelled,
              waveNLibraryGeneration == expectedGen,
              ObjectIdentifier(database) == expectedDBID else { return }
        self.playbackProgress.todayHearingDose = loadedDose
        self.todayHearingDose = loadedDose
        if let currentID = currentTrack?.id {
            await refreshTrackMarginalia(for: currentID)
        }
    }

    func resetWaveNStateForLibrarySwitch() {
        waveNLibraryGeneration &+= 1
        vaultScanOperationID &+= 1
        vaultLedgerRefreshToken &+= 1
        marginaliaLoadToken &+= 1
        earMatchPreviewToken &+= 1
        stopNeedleDrop()
        cancelFadeOutAndStop(restoreVolume: true)
        stopEarMatchProbe()
        releaseStudioLinkTelemetrySubscription()
        releaseIdleSleepAssertion()
        vaultIntegrityScanTask?.cancel()
        vaultIntegrityScanTask = nil
        isRunningVaultIntegrityScan = false
        vaultIntegrityScanProgress = nil
        stopAfterCurrentAlbum = false
        stopAfterTrackID = nil
        lyricsSyncOffsetSeconds = 0.0
        lastTriggeredBookletAnchorID = nil
        hearingDoseLastTickTime = nil
        hearingDosePendingSeconds = 0.0
        trackMarginalia = []
        vaultLedgerEntries = []
        playbackProgress.todayHearingDose = nil
        todayHearingDose = nil
        scratchTracksByID.removeAll()
        showAnnotatedFolioPopover = false
        isPressingForensicsPresented = false
    }

    // MARK: - 1. Prevent Mac Idle Sleep During Playback

    public var isIdleSleepAssertionActive: Bool {
        if let primary = primaryState { return primary.isIdleSleepAssertionActive }
        return idleSleepActivityToken != nil
    }

    func updateIdleSleepAssertionForCurrentPlaybackState() {
        guard !isSecondaryWindow else { return }
        let shouldHold = preventIdleSleepDuringPlayback && playbackStatus == .playing
        if shouldHold {
            if idleSleepActivityToken == nil {
                idleSleepActivityToken = ProcessInfo.processInfo.beginActivity(
                    options: [.idleSystemSleepDisabled],
                    reason: String(localized: "SonoKeep active audio playback")
                )
            }
        } else {
            releaseIdleSleepAssertion()
        }
    }

    func releaseIdleSleepAssertion() {
        if let token = idleSleepActivityToken {
            ProcessInfo.processInfo.endActivity(token)
            idleSleepActivityToken = nil
        }
    }

    public func setPreventIdleSleepDuringPlayback(_ enabled: Bool) {
        if let primary = primaryState {
            primary.setPreventIdleSleepDuringPlayback(enabled)
            return
        }
        preventIdleSleepDuringPlayback = enabled
        UserDefaults.standard.set(enabled, forKey: WaveNDefaultsKey.preventIdleSleep)
        updateIdleSleepAssertionForCurrentPlaybackState()
    }

    public func setKeepPlayingInMenuBarOnClose(_ enabled: Bool) {
        if let primary = primaryState {
            primary.setKeepPlayingInMenuBarOnClose(enabled)
            return
        }
        keepPlayingInMenuBarOnClose = enabled
        UserDefaults.standard.set(enabled, forKey: WaveNDefaultsKey.keepPlayingInMenuBarOnClose)
    }

    // MARK: - 2. Needle Drop Quick-Audition Mode

    /// Computes the canonical needle-drop seek offset: `min(30s, duration * startFraction)`.
    public nonisolated static func needleDropSeekPosition(
        durationSeconds: Double,
        startFraction: Double = 0.25
    ) -> Double {
        guard durationSeconds.isFinite, durationSeconds > 0 else { return 0.0 }
        let clampedFraction = max(0.0, min(0.95, startFraction.isFinite ? startFraction : 0.25))
        return min(30.0, durationSeconds * clampedFraction)
    }

    public func startNeedleDrop(
        secondsPerTrack: Double = 15.0,
        startFraction: Double = 0.25,
        from shown: [Track]? = nil
    ) async {
        if let primary = primaryState {
            await primary.startNeedleDrop(secondsPerTrack: secondsPerTrack, startFraction: startFraction, from: shown ?? displayedTracks)
            return
        }
        let clampedDuration = max(0.05, min(120.0, secondsPerTrack.isFinite ? secondsPerTrack : 15.0))
        let clampedFraction = max(0.0, min(0.95, startFraction.isFinite ? startFraction : 0.25))

        // The samples start elsewhere in the song and do not count as its place.
        if !isNeedleDropActive, let currentTrack { saveListeningState(of: currentTrack) }
        needleDropTask?.cancel()
        needleDropTask = nil
        needleDropSessionID &+= 1
        let expectedSessionID = needleDropSessionID
        let expectedGen = waveNLibraryGeneration
        needleDropSecondsPerTrack = clampedDuration
        needleDropStartFraction = clampedFraction
        isNeedleDropActive = true

        // Populate queue from visible/library tracks if nothing is currently queued
        if queueTrackIDs.isEmpty {
            // The list of a large library is not in memory.
            let list = shown ?? displayedTracks
            let sourcePool = list.isEmpty ? ((try? await wholeLibraryTracks()) ?? []) : list
            guard isNeedleDropActive, needleDropSessionID == expectedSessionID, waveNLibraryGeneration == expectedGen else { return }
            let playable = sourcePool.filter { !$0.isOffline }
            guard !playable.isEmpty else {
                isNeedleDropActive = false
                showToast(String(localized: "Needle Drop"), detail: String(localized: "No playable tracks available"))
                return
            }
            cacheResolvedTracks(playable)
            queueManager.replaceQueue(playable.map(\.id), startAt: 0, tracksByID: tracksByID)
            syncQueueSnapshot()
            await startPlaybackOfCurrentQueueTrack(ignoreSavedResume: true)
            guard !Task.isCancelled,
                  isNeedleDropActive,
                  needleDropSessionID == expectedSessionID,
                  waveNLibraryGeneration == expectedGen else {
                return
            }
            if currentTrack == nil, let first = playable.first {
                currentTrack = first
            }
        } else if currentTrack == nil {
            await startPlaybackOfCurrentQueueTrack(ignoreSavedResume: true)
            guard !Task.isCancelled,
                  isNeedleDropActive,
                  needleDropSessionID == expectedSessionID,
                  waveNLibraryGeneration == expectedGen else {
                return
            }
        } else if playbackStatus == .paused {
            playbackEngine.resume()
        } else if playbackEngine.status == .stopped {
            // After Stop the first sample was silent.
            await startPlaybackOfCurrentQueueTrack(ignoreSavedResume: true)
        }

        guard !Task.isCancelled,
              isNeedleDropActive,
              needleDropSessionID == expectedSessionID,
              waveNLibraryGeneration == expectedGen else {
            return
        }

        if let activeTrack = currentTrack {
            let dur = max(playbackProgress.durationSeconds, activeTrack.effectiveDurationSeconds)
            let seekTarget = Self.needleDropSeekPosition(durationSeconds: dur, startFraction: clampedFraction)
            await seekInternalPreservingNeedleDrop(
                to: seekTarget,
                expectedSessionID: expectedSessionID,
                expectedGen: expectedGen
            )
        }

        guard !Task.isCancelled,
              isNeedleDropActive,
              needleDropSessionID == expectedSessionID,
              waveNLibraryGeneration == expectedGen else {
            return
        }

        needleDropTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                guard let self,
                      self.isNeedleDropActive,
                      self.needleDropSessionID == expectedSessionID,
                      self.waveNLibraryGeneration == expectedGen else { return }
                let nanos = UInt64(clamped: (self.needleDropSecondsPerTrack * 1_000_000_000.0).rounded())
                do {
                    try await Task.sleep(nanoseconds: max(10_000_000, nanos))
                } catch {
                    return
                }
                guard !Task.isCancelled,
                      self.isNeedleDropActive,
                      self.needleDropSessionID == expectedSessionID,
                      self.waveNLibraryGeneration == expectedGen else { return }
                // Pause means pause. It goes on from here with Play.
                if self.playbackEngine.status == .paused { continue }
                let advanced = await self.performNeedleDropAdvanceStep(
                    expectedSessionID: expectedSessionID,
                    expectedGen: expectedGen
                )
                guard !Task.isCancelled,
                      self.isNeedleDropActive,
                      self.needleDropSessionID == expectedSessionID,
                      self.waveNLibraryGeneration == expectedGen else { return }
                if !advanced {
                    self.stopNeedleDrop()
                    return
                }
            }
        }

        showToast(
            String(localized: "Needle Drop Active"),
            detail: String(localized: "\(Int(clamped: clampedDuration.rounded()))s per track · starts at \(Int((clampedFraction * 100).rounded()))%")
        )
    }

    public func stopNeedleDrop() {
        if let primary = primaryState {
            primary.stopNeedleDrop()
            return
        }
        needleDropSessionID &+= 1
        needleDropTask?.cancel()
        needleDropTask = nil
        if isNeedleDropActive {
            isNeedleDropActive = false
        }
    }

    @discardableResult
    internal func performNeedleDropAdvanceStep(
        expectedSessionID: UInt64? = nil,
        expectedGen: UInt64? = nil
    ) async -> Bool {
        let sessionID = expectedSessionID ?? needleDropSessionID
        let gen = expectedGen ?? waveNLibraryGeneration
        guard !Task.isCancelled,
              isNeedleDropActive,
              needleDropSessionID == sessionID,
              waveNLibraryGeneration == gen else {
            return false
        }
        guard let nextID = queueManager.nextTrack(manual: true) else {
            playbackEngine.stop()
            return false
        }
        syncQueueSnapshot()
        let started = await startPlaybackOfCurrentQueueTrack(ignoreSavedResume: true)
        if let hook = onAfterNeedleDropStartTrackForTesting {
            await hook()
        }
        guard !Task.isCancelled,
              isNeedleDropActive,
              needleDropSessionID == sessionID,
              waveNLibraryGeneration == gen else {
            return false
        }
        if !started, let resolved = await resolveFullTrack(id: nextID) {
            guard !Task.isCancelled,
                  isNeedleDropActive,
                  needleDropSessionID == sessionID,
                  waveNLibraryGeneration == gen else {
                return false
            }
            currentTrack = resolved
        }
        guard !Task.isCancelled,
              isNeedleDropActive,
              needleDropSessionID == sessionID,
              waveNLibraryGeneration == gen else {
            return false
        }
        if let active = currentTrack {
            let dur = max(playbackProgress.durationSeconds, active.effectiveDurationSeconds)
            let seekTarget = Self.needleDropSeekPosition(durationSeconds: dur, startFraction: needleDropStartFraction)
            await seekInternalPreservingNeedleDrop(
                to: seekTarget,
                expectedSessionID: sessionID,
                expectedGen: gen
            )
        }
        return !Task.isCancelled
            && isNeedleDropActive
            && needleDropSessionID == sessionID
            && waveNLibraryGeneration == gen
    }

    private func seekInternalPreservingNeedleDrop(
        to seconds: Double,
        expectedSessionID: UInt64,
        expectedGen: UInt64
    ) async {
        guard !Task.isCancelled,
              isNeedleDropActive,
              needleDropSessionID == expectedSessionID,
              waveNLibraryGeneration == expectedGen else {
            return
        }
        lastObservedPlaybackTime = seconds
        playbackProgress.currentTimeSeconds = seconds
        // A song that did not open leaves the engine stopped. It would open the one before again, paused.
        if playbackEngine.status != .stopped { try? await playbackEngine.seek(to: seconds) }
        guard !Task.isCancelled,
              isNeedleDropActive,
              needleDropSessionID == expectedSessionID,
              waveNLibraryGeneration == expectedGen else {
            return
        }
        updateExternalNowPlaying()
    }

    // MARK: - 3. Cursor Follows Playback & Playback Follows Cursor

    public func setCursorFollowsPlayback(_ enabled: Bool) {
        if let primary = primaryState {
            primary.setCursorFollowsPlayback(enabled)
            return
        }
        cursorFollowsPlayback = enabled
        UserDefaults.standard.set(enabled, forKey: WaveNDefaultsKey.cursorFollowsPlayback)
        if enabled, let track = currentTrack {
            handleCursorFollowsPlaybackIfNeeded(newTrack: track)
        }
    }

    public func setPlaybackFollowsCursor(_ enabled: Bool) {
        if let primary = primaryState {
            primary.setPlaybackFollowsCursor(enabled)
            return
        }
        playbackFollowsCursor = enabled
        UserDefaults.standard.set(enabled, forKey: WaveNDefaultsKey.playbackFollowsCursor)
        preloadNextInEngine()
    }

    internal func handleCursorFollowsPlaybackIfNeeded(newTrack: Track?) {
        guard cursorFollowsPlayback, let track = newTrack else { return }
        if selectedTrackIDs != [track.id] {
            selectedTrackIDs = [track.id]
        }
        NotificationCenter.default.post(
            name: Notification.Name("audio.sonokeep.revealCurrentTrack"),
            object: track.id,
            userInfo: [
                "trackID": track.id,
                "stateID": ObjectIdentifier(self)
            ]
        )
    }

    internal func resolvePlaybackFollowsCursorTarget(excluding finishedTrackID: UUID) async -> Track? {
        guard playbackFollowsCursor else { return nil }
        guard let candidateID = selectedTrackIDs.first(where: { $0 != finishedTrackID }) else {
            return nil
        }
        guard let track = await resolveFullTrack(id: candidateID), !track.isOffline else {
            return nil
        }
        return track
    }

    // MARK: - 4. One-Click "Play Random Album" (⌥⌘R)

    @discardableResult
    public func playRandomAlbum(unheardOnly: Bool = false, from shown: [Track]? = nil) async -> GroupedAlbum? {
        if let primary = primaryState {
            // Out of the list in this window, not the one the first window happens to show.
            return await primary.playRandomAlbum(unheardOnly: unheardOnly, from: shown ?? displayedTracks)
        }
        if isVirtualizedLibraryMode && allTracks.isEmpty && (shown ?? displayedTracks).isEmpty {
            await ensureAllTracksHydratedIfNeeded()
        }
        let list = shown ?? displayedTracks
        let poolSource = !list.isEmpty ? list : allTracks
        let playablePool = poolSource.filter { !$0.isOffline }
        let allGrouped = AlbumGrouper.group(tracks: playablePool).filter { !$0.tracks.isEmpty }
        guard !allGrouped.isEmpty else {
            showToast(String(localized: "Play Random Album"), detail: String(localized: "No playable albums in current view"))
            return nil
        }

        let heardKeys = Set(heardInFullSessions.map(\.albumKey))
        var candidates = allGrouped
        if unheardOnly {
            let unheard = allGrouped.filter { album in
                !heardKeys.contains(album.id) && album.tracks.allSatisfy { $0.playCount == 0 }
            }
            if !unheard.isEmpty {
                candidates = unheard
            }
        }

        // Prefer a different album from the currently playing one when 2+ candidates exist
        if candidates.count > 1, let cur = currentTrack {
            let currentKey = AlbumGrouper.canonicalAlbumKey(for: cur)
            let others = candidates.filter { $0.id != currentKey }
            if !others.isEmpty {
                candidates = others
            }
        }

        guard let picked = candidates.randomElement() else { return nil }
        await startAlbumSession(
            albumKey: picked.id,
            title: picked.title,
            artist: picked.albumArtist,
            tracks: picked.tracks
        )
        showToast(String(localized: "Random Album"), detail: "\(GroupedNames.shown(picked.title)) — \(GroupedNames.shown(picked.albumArtist))")
        return picked
    }

    // MARK: - 5. Stop After Current Album, Per-Queued-Row Stop Fence & Fade Out (3s)

    public func toggleStopAfterTrack(_ trackID: UUID) {
        if let primary = primaryState {
            primary.toggleStopAfterTrack(trackID)
            return
        }
        if stopAfterTrackID == trackID {
            stopAfterTrackID = nil
            showToast(String(localized: "Stop Fence Cleared"))
        } else {
            stopAfterTrackID = trackID
            let name = queuedTrack(for: trackID)?.displayTitle ?? String(localized: "selected track")
            showToast(String(localized: "Will Stop After"), detail: name)
        }
    }

    internal func shouldStopAfterTrackFinished(_ finished: Track) -> (shouldStop: Bool, reason: String?) {
        if stopAfterCurrent {
            return (true, "Stop After Current Track")
        }
        if let fenceID = stopAfterTrackID, fenceID == finished.id {
            return (true, "Queued Stop Fence")
        }
        if stopAfterCurrentAlbum {
            let finishedAlbumKey = AlbumGrouper.canonicalAlbumKey(for: finished)
            let nextID = queueManager.upcomingTrackIDs.first
            if let nextID, let nextTrack = queuedTrack(for: nextID) {
                let nextAlbumKey = AlbumGrouper.canonicalAlbumKey(for: nextTrack)
                if nextAlbumKey != finishedAlbumKey {
                    return (true, "End of Album")
                }
            } else {
                return (true, "End of Album")
            }
        }
        return (false, nil)
    }

    internal func shouldSuppressNextTrackPreloadForWaveN() -> Bool {
        // Fading out to stop: a song that ends before that is the last one.
        if stopAfterCurrent || fadeOutStopTask != nil { return true }
        if let current = currentTrack {
            if let fenceID = stopAfterTrackID, fenceID == current.id {
                return true
            }
            if stopAfterCurrentAlbum {
                let currentAlbumKey = AlbumGrouper.canonicalAlbumKey(for: current)
                if let nextID = queueManager.upcomingTrackIDs.first,
                   let nextTrack = queuedTrack(for: nextID) {
                    if AlbumGrouper.canonicalAlbumKey(for: nextTrack) != currentAlbumKey {
                        return true
                    }
                } else {
                    return true
                }
            }
            if playbackFollowsCursor,
               let cursorID = selectedTrackIDs.first(where: { $0 != current.id }),
               cursorID != queueManager.upcomingTrackIDs.first {
                return true
            }
        }
        if autoSkipLowRatedInShuffle && shuffleMode != .off,
           let nextID = queueManager.upcomingTrackIDs.first,
           let nextTrack = queuedTrack(for: nextID),
           shouldAutoSkipInShuffle(nextTrack) {
            return true
        }
        return false
    }

    public func fadeOutAndStop(seconds: Double = 3.0) {
        if let primary = primaryState {
            primary.fadeOutAndStop(seconds: seconds)
            return
        }
        stopNeedleDrop()
        cancelFadeOutAndStop(restoreVolume: false)

        let clampedDuration = max(0.1, min(30.0, seconds.isFinite ? seconds : 3.0))
        guard playbackStatus == .playing else {
            if internetRadioPlayer.isOn {
                internetRadioPlayer.fadeOut(over: clampedDuration, stopping: true)
                return
            }
            stopPlayback()
            return
        }

        let startGen = waveNLibraryGeneration
        playbackEngine.startSmoothFadeOut(durationSeconds: clampedDuration)
        let waitNanos = UInt64(clamped: (clampedDuration * 1_000_000_000.0).rounded())

        fadeOutStopTask = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(nanoseconds: max(20_000_000, waitNanos))
            } catch {
                return
            }
            guard !Task.isCancelled, let self else { return }
            self.fadeOutStopTask = nil
            guard self.waveNLibraryGeneration == startGen else { return }
            self.stopPlayback()
        }
        preloadNextInEngine()
        // In the last seconds of a song the next one is already buffered.
        playbackEngine.dropBufferedTransition()
    }

    /// The next song may already be buffered or mixed in when "stop after this one" is chosen.
    internal func dropBufferedTransitionIfStoppingNow() {
        guard let current = currentTrack, shouldStopAfterTrackFinished(current).shouldStop else { return }
        playbackEngine.dropBufferedTransition()
    }

    internal func cancelFadeOutAndStop(restoreVolume: Bool) {
        guard fadeOutStopTask != nil else { return }
        fadeOutStopTask?.cancel()
        fadeOutStopTask = nil
        preloadNextInEngine()
        if restoreVolume {
            playbackEngine.cancelSmoothFadeOut()
        }
    }

    // MARK: - 6. Auto-Skip ≤ 1★ Tracks in Shuffle

    public func setAutoSkipLowRatedInShuffle(_ enabled: Bool) {
        if let primary = primaryState {
            primary.setAutoSkipLowRatedInShuffle(enabled)
            return
        }
        autoSkipLowRatedInShuffle = enabled
        UserDefaults.standard.set(enabled, forKey: WaveNDefaultsKey.autoSkipLowRatedInShuffle)
        preloadNextInEngine()
    }

    /// Returns `true` when Shuffle is active, the preference is enabled, and the track is explicitly rated `≤ 1★` (`1...20` on 0...100 scale; unrated `0` is never skipped).
    public func shouldAutoSkipInShuffle(_ track: Track) -> Bool {
        autoSkipLowRatedInShuffle && shuffleMode != .off && track.rating > 0 && track.rating <= 20
    }

    // MARK: - 7. Smart Playlist Evaluation (with `.playlist` membership wired)

    public func evaluateSmartPlaylist(
        _ playlist: SmartPlaylist,
        against tracks: [Track]? = nil,
        randomSeed: UInt64? = nil
    ) -> [Track] {
        let sourceNames = Dictionary(sources.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
        return smartPlaylistEvaluator.evaluate(
            playlist,
            tracks: tracks ?? allTracks,
            virtualTagDefinitions: virtualTags,
            sourceNames: sourceNames,
            randomSeed: randomSeed ?? Self.randomOrderSeed,
            manualPlaylists: manualPlaylists,
            smartPlaylists: smartPlaylists
        )
    }

    // MARK: - 8. Night Contour (ISO 226:2023), Fine Digital Trim & Headroom Clipping

    public var currentTrackEstimatedLUFS: Double {
        if let rgDb = currentTrack?.replayGainTrackDb, rgDb.isFinite {
            // ReplayGain 2.0 reference is -18.0 LUFS: trackLUFS = -18.0 - replayGainTrackDb
            return max(-36.0, min(0.0, -18.0 - rgDb))
        }
        return -14.0
    }

    public func updateNightContourSettings(_ updated: NightContourSettings) {
        if let primary = primaryState {
            primary.updateNightContourSettings(updated)
            return
        }
        var synced = updated
        synced.listeningVolumeLinear = effectiveNightContourLinearVolume()
        synced.targetTrackLUFS = currentTrackEstimatedLUFS
        nightContourSettings = synced
        playbackEngine.nightContourSettings = synced
        if let encoded = try? JSONEncoder().encode(synced) {
            UserDefaults.standard.set(encoded, forKey: WaveNDefaultsKey.nightContourJSON)
        }
    }

    internal func syncNightContourInputsToEngine() {
        guard !isSecondaryWindow else { return }
        var updated = nightContourSettings
        let linear = effectiveNightContourLinearVolume()
        let lufs = currentTrackEstimatedLUFS
        let changed = abs(updated.listeningVolumeLinear - linear) > 1e-4 || abs(updated.targetTrackLUFS - lufs) > 1e-2
        if changed {
            updated.listeningVolumeLinear = linear
            updated.targetTrackLUFS = lufs
            // Avoid publishing `nightContourSettings` on every volume slider pixel when Night Contour is OFF.
            if updated.isEnabled {
                nightContourSettings = updated
            }
        }
        if playbackEngine.nightContourSettings != updated {
            playbackEngine.nightContourSettings = updated
        }
    }

    /// Night Contour's inputs as they are right now. `nightContourSettings` keeps old volume and loudness values
    /// while Night Contour is off, so level estimates must not read them from there.
    internal var liveNightContourSettings: NightContourSettings {
        if let primary = primaryState { return primary.liveNightContourSettings }
        var live = nightContourSettings
        live.listeningVolumeLinear = effectiveNightContourLinearVolume()
        live.targetTrackLUFS = currentTrackEstimatedLUFS
        return live
    }

    /// The level Hearing Dose counts with. Every dB in the track or from ReplayGain is a dB at the ear, while Night
    /// Contour goes only half way so that its tone does not jump between the tracks of an album.
    internal var hearingDoseLevelDb: Double {
        let live = liveNightContourSettings
        // The loudness was measured on all channels, and the mix to stereo is quieter. ReplayGain gives that back.
        let mixDb = SurroundMixLevel.quieterDb(channels: currentTrack?.channels ?? 2)
        let trackLUFS = live.targetTrackLUFS + playbackEngine.audibleReplayGainDb - mixDb
        return max(30.0, live.referenceSPLdB - live.volumeAttenuationDb + (trackLUFS + 14.0))
    }

    private func effectiveNightContourLinearVolume() -> Double {
        // DoP always leaves at full level.
        if playbackEngine.isDoPActive { return 1.0 }
        let volLinear = Double(AudioPlaybackEngine.perceptualVolumeToLinear(volume))
        let trimLinear = pow(10.0, max(-24.0, min(0.0, fineDigitalTrimDb)) / 20.0)
        return max(0.001, min(1.0, volLinear * trimLinear))
    }

    public func setFineDigitalTrimDb(_ db: Double) {
        if let primary = primaryState {
            primary.setFineDigitalTrimDb(db)
            return
        }
        let clamped = db.isFinite ? max(-24.0, min(0.0, (db * 10.0).rounded() / 10.0)) : 0.0
        fineDigitalTrimDb = clamped
        playbackEngine.fineDigitalTrimDb = clamped
        UserDefaults.standard.set(clamped, forKey: WaveNDefaultsKey.fineDigitalTrimDb)
        if let deviceUID = activeOutputDevice?.uid {
            var map = loadFineTrimByDeviceMap()
            map[deviceUID] = clamped
            saveFineTrimByDeviceMap(map)
        }
        syncNightContourInputsToEngine()
    }

    internal func loadFineTrimForActiveOutputDeviceIfStored() {
        guard !isSecondaryWindow, let deviceUID = activeOutputDevice?.uid else { return }
        let map = loadFineTrimByDeviceMap()
        let stored = map[deviceUID] ?? 0.0
        let clamped = max(-24.0, min(0.0, stored))
        if abs(fineDigitalTrimDb - clamped) > 0.01 {
            fineDigitalTrimDb = clamped
            playbackEngine.fineDigitalTrimDb = clamped
            syncNightContourInputsToEngine()
        }
    }

    private func loadFineTrimByDeviceMap() -> [String: Double] {
        guard let data = UserDefaults.standard.data(forKey: WaveNDefaultsKey.fineDigitalTrimByDeviceJSON),
              let decoded = try? JSONDecoder().decode([String: Double].self, from: data) else {
            return [:]
        }
        return decoded
    }

    private func saveFineTrimByDeviceMap(_ map: [String: Double]) {
        if let data = try? JSONEncoder().encode(map) {
            UserDefaults.standard.set(data, forKey: WaveNDefaultsKey.fineDigitalTrimByDeviceJSON)
        }
    }

    public func resetClippingCounter() {
        if let primary = primaryState {
            primary.resetClippingCounter()
            return
        }
        playbackEngine.resetClippingCounter()
        playbackProgress.clippingMetrics = .zero
        if clippingMetrics != .zero {
            clippingMetrics = .zero
        }
    }

    /// Applies the clipping detector's suggested headroom attenuation cleanly into Stereo Matrix digital headroom
    /// and clears the latched clipping counter.
    @discardableResult
    public func applySuggestedHeadroomAttenuation(overrideMetrics: ClippingMetrics? = nil) -> Double {
        if let primary = primaryState {
            return primary.applySuggestedHeadroomAttenuation(overrideMetrics: overrideMetrics)
        }
        let liveMetrics = playbackProgress.clippingMetrics.isClipped ? playbackProgress.clippingMetrics : clippingMetrics
        let metrics = overrideMetrics ?? liveMetrics
        let suggested = metrics.suggestedAttenuationDb
        guard suggested < -0.05 else {
            return preferences.stereoMatrixSettings.isEnabled ? preferences.stereoMatrixSettings.headroomDb : 0.0
        }

        var matrix: StereoMatrixSettings
        let appliedHeadroom: Double
        if preferences.stereoMatrixSettings.isEnabled {
            matrix = preferences.stereoMatrixSettings
            appliedHeadroom = max(-12.0, min(0.0, ((matrix.headroomDb + suggested) * 10.0).rounded() / 10.0))
            matrix.headroomDb = appliedHeadroom
        } else {
            appliedHeadroom = max(-12.0, min(0.0, (suggested * 10.0).rounded() / 10.0))
            matrix = StereoMatrixSettings(isEnabled: true, headroomDb: appliedHeadroom)
        }
        updateStereoMatrixSettings(matrix)
        resetClippingCounter()
        showToast(
            String(localized: "Headroom Applied"),
            detail: String(localized: "Digital headroom set to \(shownNumber("%.1f", appliedHeadroom)) dB")
        )
        return appliedHeadroom
    }

    // MARK: - 9. Tone Console, EqualizerAPO Import/Export & EarMatch Bench

    public func updateToneConsoleSettings(_ settings: ToneConsoleSettings) {
        if let primary = primaryState {
            primary.updateToneConsoleSettings(settings)
            return
        }
        toneConsoleSettings = settings
        if let data = try? JSONEncoder().encode(settings) {
            UserDefaults.standard.set(data, forKey: WaveNDefaultsKey.toneConsoleJSON)
        }
    }

    private static let toneConsoleSubBassBandID = UUID(uuidString: "50C0701E-0001-4000-8000-000000000001")!
    private static let toneConsoleWarmthBandID = UUID(uuidString: "50C0701E-0002-4000-8000-000000000002")!
    private static let toneConsoleVocalBandID = UUID(uuidString: "50C0701E-0003-4000-8000-000000000003")!
    private static let toneConsoleDeEssBandID = UUID(uuidString: "50C0701E-0004-4000-8000-000000000004")!
    private static let toneConsoleSparkleBandID = UUID(uuidString: "50C0701E-0005-4000-8000-000000000005")!
    private static let toneConsoleAirBandID = UUID(uuidString: "50C0701E-0006-4000-8000-000000000006")!
    private static let toneConsoleBandIDs: Set<UUID> = [
        toneConsoleSubBassBandID,
        toneConsoleWarmthBandID,
        toneConsoleVocalBandID,
        toneConsoleDeEssBandID,
        toneConsoleSparkleBandID,
        toneConsoleAirBandID
    ]

    private static func taggedToneConsoleBand(_ band: EQBand) -> EQBand {
        var tagged = band
        switch (Int(clamped: band.frequencyHz.rounded()), band.filterType) {
        case (55, .lowShelf): tagged.id = toneConsoleSubBassBandID
        case (180, .peaking): tagged.id = toneConsoleWarmthBandID
        case (2_400, .peaking): tagged.id = toneConsoleVocalBandID
        case (6_800, .peaking): tagged.id = toneConsoleDeEssBandID
        case (9_500, .peaking): tagged.id = toneConsoleSparkleBandID
        case (14_500, .highShelf): tagged.id = toneConsoleAirBandID
        default: break
        }
        return tagged
    }

    /// Maps active Tone Console macro sliders into transparent parametric EQ bands + conservative headroom preamp.
    /// Respects protected bit-perfect/DoP output bypass & ABX blind session locks, and replaces only Tone Console
    /// bands while preserving existing EarMatch resonance notches and manual parametric filters.
    public func applyToneConsoleToParametricEQ() {
        if let primary = primaryState {
            primary.applyToneConsoleToParametricEQ()
            return
        }
        if playbackEngine.protectedOutputDSPStatus.isBypassed {
            showToast(
                String(localized: "Tone Console Bypassed"),
                detail: playbackEngine.protectedOutputDSPStatus.protectedShortReason ?? String(localized: "EQ is bypassed during bit-perfect/protected output.")
            )
            return
        }
        if isABXBlindSessionActive || playbackEngine.isPrivateABXAuditionActive {
            showToast(String(localized: "Tone Console Locked"), detail: String(localized: "EQ changes are disabled during an active ABX blind test."))
            return
        }

        var activeSettings = toneConsoleSettings
        activeSettings.isEnabled = true
        updateToneConsoleSettings(activeSettings)

        let toneBands = ToneConsoleMapper.parametricBands(for: activeSettings).map(Self.taggedToneConsoleBand)
        let tonePreamp = ToneConsoleMapper.recommendedPreampDb(for: activeSettings)
        let preservedBands = playbackEngine.equalizer.parametricBands.filter { !Self.toneConsoleBandIDs.contains($0.id) }
        let mergedBands = preservedBands + toneBands
        let basePreamp = preampBeforeToneConsole()
        let resolvedPreamp = Self.preampWithToneConsole(
            basePreampDb: basePreamp, tonePreampDb: tonePreamp,
            graphicGainsDb: playbackEngine.equalizer.graphicGainsDb, otherBands: preservedBands, toneBands: toneBands
        )

        playbackEngine.equalizer.parametricBands = mergedBands
        playbackEngine.equalizer.preampDb = resolvedPreamp
        UserDefaults.standard.set([basePreamp, resolvedPreamp], forKey: WaveNDefaultsKey.toneConsolePreampPair)
        persistLiveEqualizerSettings(enableEQ: true)
        if case .deviceDisabled(let deviceName) = activeAutoEQRoute.source {
            showToast(String(localized: "Tone Console Saved"), detail: String(localized: "You won't hear it yet: a rule turns EQ off for \(deviceName)."))
            return
        }
        showToast(
            String(localized: "Tone Console Applied"),
            detail: toneBands.isEmpty ? String(localized: "Flat neutral response") : String(localized: "\(toneBands.count) mastering bands · Preamp \(shownNumber("%.1f dB", resolvedPreamp))")
        )
    }

    /// Sets the Tone Console sliders to zero and takes its bands and preamp back out of the EQ.
    public func resetToneConsole() {
        if let primary = primaryState {
            primary.resetToneConsole()
            return
        }
        guard !playbackEngine.protectedOutputDSPStatus.isBypassed, !isABXBlindSessionActive else { return }
        updateToneConsoleSettings(.flat)
        let bands = playbackEngine.equalizer.parametricBands
        let remaining = bands.filter { !Self.toneConsoleBandIDs.contains($0.id) }
        guard remaining.count != bands.count else { return }
        let basePreamp = preampBeforeToneConsole()
        playbackEngine.equalizer.parametricBands = remaining
        playbackEngine.equalizer.preampDb = basePreamp
        UserDefaults.standard.removeObject(forKey: WaveNDefaultsKey.toneConsolePreampPair)
        persistLiveEqualizerSettings()
    }

    /// Low enough for the tone controls and the listener's own equalizer together: their boosts add up.
    nonisolated static func preampWithToneConsole(
        basePreampDb: Double, tonePreampDb: Double, graphicGainsDb: [Double], otherBands: [EQBand], toneBands: [EQBand]
    ) -> Double {
        if otherBands.isEmpty, graphicGainsDb.allSatisfy({ abs($0) <= 1e-4 }) { return tonePreampDb }
        let whole = EQSettings(isEnabled: true, graphicGainsDb: graphicGainsDb, parametricBands: otherBands + toneBands)
        return min(basePreampDb, tonePreampDb, EqualizerDSP.peakBoostAndRecommendedPreamp(for: whole).recommendedPreampDb)
    }

    private func preampBeforeToneConsole() -> Double {
        let equalizer = playbackEngine.equalizer
        return Self.preampBeforeToneConsole(
            currentPreampDb: equalizer.preampDb,
            hasToneBands: equalizer.parametricBands.contains { Self.toneConsoleBandIDs.contains($0.id) },
            hasOtherBands: equalizer.parametricBands.contains { !Self.toneConsoleBandIDs.contains($0.id) },
            rememberedPair: UserDefaults.standard.array(forKey: WaveNDefaultsKey.toneConsolePreampPair) as? [Double]
        )
    }

    /// The preamp to return to when Tone Console's bands change or go away.
    /// If the preamp was moved by hand since the last Apply, the hand-set value stays.
    nonisolated static func preampBeforeToneConsole(
        currentPreampDb: Double,
        hasToneBands: Bool,
        hasOtherBands: Bool,
        rememberedPair: [Double]?
    ) -> Double {
        guard hasToneBands else { return currentPreampDb }
        if let pair = rememberedPair, pair.count == 2 {
            return abs(pair[1] - currentPreampDb) < 0.05 ? pair[0] : currentPreampDb
        }
        return hasOtherBands ? currentPreampDb : 0.0
    }

    @discardableResult
    public func importEqualizerAPOText(_ text: String, defaultName: String = String(localized: "Imported APO Profile")) -> EqualizerAPOParsedProfile {
        if let primary = primaryState {
            return primary.importEqualizerAPOText(text, defaultName: defaultName)
        }
        let parsed = EqualizerAPOCodec.parse(text, defaultName: defaultName)
        guard !parsed.bands.isEmpty else {
            showToast(String(localized: "EqualizerAPO Import"), detail: String(localized: "No valid Filter lines found."), isError: true)
            return parsed
        }
        let preset = EQPreset(
            id: "apo-\(UUID().uuidString)",
            name: parsed.name,
            preampDb: parsed.preampDb,
            graphicGainsDb: Array(repeating: 0.0, count: 10),
            parametricBands: parsed.bands,
            isBuiltIn: false
        )
        playbackEngine.equalizer.preampDb = preset.preampDb
        playbackEngine.equalizer.graphicGainsDb = preset.graphicGainsDb
        playbackEngine.equalizer.parametricBands = preset.parametricBands
        if !preferences.eqEnabled {
            setEqualizerMasterEnabled(true)
        }
        saveEQPreset(preset)
        if case .deviceDisabled(let deviceName) = activeAutoEQRoute.source {
            showToast(
                String(localized: "Imported EqualizerAPO Profile"),
                detail: String(localized: "\(preset.name) is saved, but a rule turns EQ off for \(deviceName).")
            )
            return parsed
        }
        showToast(
            String(localized: "Imported EqualizerAPO Profile"),
            detail: String(localized: "\(preset.name) (\(parsed.bands.count) bands · \(shownNumber("%.1f dB", parsed.preampDb)))")
        )
        return parsed
    }

    public func presentImportEqualizerAPOPanel() {
        let panel = NSOpenPanel()
        panel.title = String(localized: "Import EqualizerAPO / AutoEQ Profile (.txt)")
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.plainText]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let text = try TextEncodingDetector.text(of: url)
            let baseName = url.deletingPathExtension().lastPathComponent
            showEqualizerFileWarnings(importEqualizerAPOText(text, defaultName: baseName))
        } catch {
            showToast(String(localized: "EqualizerAPO Import Failed"), detail: error.plainText, isError: true)
        }
    }

    /// Names what an equalizer file asked for and did not get. A toast is gone before four lines are read.
    func showEqualizerFileWarnings(_ parsed: EqualizerAPOParsedProfile) {
        guard !parsed.warnings.isEmpty else { return }
        let alert = NSAlert()
        alert.messageText = String(localized: "EqualizerAPO Import")
        alert.informativeText = parsed.warningText
        alert.runModal()
    }

    public func previewEarMatchProbe() async {
        if let primary = primaryState {
            await primary.previewEarMatchProbe()
            return
        }
        guard !Task.isCancelled else { return }
        // Clear any prior natural-completion latch before starting a new probe so Probe #1 EOF
        // cannot fire a stale completion while Probe #2 is preparing or playing.
        playbackEngine.stopEarMatchPreview()
        earMatchPreviewToken &+= 1
        let expectedToken = earMatchPreviewToken
        let expectedGen = waveNLibraryGeneration
        isEarMatchPreviewActive = true
        do {
            try await withTaskCancellationHandler {
                try await playbackEngine.previewEarMatch(earMatchProbeConfig)
            } onCancel: {
                Task { @MainActor [weak self] in
                    self?.stopEarMatchProbe()
                }
            }
            if Task.isCancelled || earMatchPreviewToken != expectedToken || waveNLibraryGeneration != expectedGen {
                playbackEngine.stopEarMatchPreview()
                if earMatchPreviewToken == expectedToken {
                    isEarMatchPreviewActive = false
                }
            }
        } catch is CancellationError {
            playbackEngine.stopEarMatchPreview()
            if earMatchPreviewToken == expectedToken {
                isEarMatchPreviewActive = false
            }
        } catch {
            if earMatchPreviewToken == expectedToken {
                isEarMatchPreviewActive = false
            }
            showToast(String(localized: "EarMatch Probe Unavailable"), detail: error.plainText, isError: true)
        }
    }

    public func stopEarMatchProbe() {
        if let primary = primaryState {
            primary.stopEarMatchProbe()
            return
        }
        earMatchPreviewToken &+= 1
        playbackEngine.stopEarMatchPreview()
        isEarMatchPreviewActive = false
    }

    public func dropEarMatchNotchPin(
        frequencyHz: Double? = nil,
        gainDb: Double = -3.0,
        q: Double = 5.0,
        note: String = ""
    ) {
        if let primary = primaryState {
            primary.dropEarMatchNotchPin(frequencyHz: frequencyHz, gainDb: gainDb, q: q, note: note)
            return
        }
        let freq = frequencyHz ?? earMatchProbeConfig.frequencyHz
        let pin = EarMatchNotchPin(frequencyHz: freq, gainDb: gainDb, q: q, note: note)
        earMatchNotchPins.append(pin)
        persistEarMatchNotchPins()
    }

    public func removeEarMatchNotchPin(id: UUID) {
        if let primary = primaryState {
            primary.removeEarMatchNotchPin(id: id)
            return
        }
        earMatchNotchPins.removeAll { $0.id == id }
        persistEarMatchNotchPins()
    }

    public func applyEarMatchNotchesToParametricEQ() {
        if let primary = primaryState {
            primary.applyEarMatchNotchesToParametricEQ()
            return
        }
        guard !earMatchNotchPins.isEmpty else { return }
        var bands = playbackEngine.equalizer.parametricBands
        let pinBands = earMatchNotchPins.map { $0.asEQBand() }
        let pinIDs = Set(pinBands.map(\.id))
        bands.removeAll { pinIDs.contains($0.id) }
        bands.append(contentsOf: pinBands)
        playbackEngine.equalizer.parametricBands = bands
        playbackEngine.equalizer.preampDb = min(
            playbackEngine.equalizer.preampDb,
            EqualizerDSP.safePreampDb(forBands: bands.filter(\.isEnabled))
        )
        persistLiveEqualizerSettings(enableEQ: true)
        showToast(String(localized: "EarMatch Notches Applied"), detail: String(localized: "\(pinBands.count) resonance filters added to Parametric EQ"))
    }

    public func exportEarMatchNotchesAsAPO() -> String {
        let bands = earMatchNotchPins.map { $0.asEQBand() }
        return EqualizerAPOCodec.export(
            name: "SonoKeep EarMatch Notches",
            preampDb: EqualizerDSP.safePreampDb(forBands: bands),
            bands: bands
        )
    }

    private func persistEarMatchNotchPins() {
        if let data = try? JSONEncoder().encode(earMatchNotchPins) {
            UserDefaults.standard.set(data, forKey: WaveNDefaultsKey.earMatchPinsJSON)
        }
    }

    // MARK: - 10. Periodic Offline Hearing Dose Accumulation (NIOSH / WHO-ITU)

    internal func handleHearingDoseStatusChanged(_ status: PlaybackStatus) {
        guard !isSecondaryWindow else { return }
        if status == .playing {
            hearingDoseLastTickTime = Date()
        } else {
            flushPendingHearingDose(force: true)
            hearingDoseLastTickTime = nil
        }
    }

    internal func handleWaveNPlaybackTimeTick(elapsed: Double) {
        guard !isSecondaryWindow else { return }
        if playbackStatus == .playing {
            let now = Date()
            if let last = hearingDoseLastTickTime {
                let delta = now.timeIntervalSince(last)
                if delta > 0 && delta <= 5.0 && !isMuted {
                    hearingDosePendingSeconds += delta
                }
            }
            hearingDoseLastTickTime = now
            if hearingDosePendingSeconds >= 10.0 {
                flushPendingHearingDose(force: false)
            }
        }
        checkBookletAnchorAutoJump(at: elapsed)
    }

    internal func flushPendingHearingDose(force: Bool) {
        guard !isSecondaryWindow else { return }
        let slice = hearingDosePendingSeconds
        guard slice >= (force ? 0.5 : 10.0) else { return }
        hearingDosePendingSeconds = 0.0
        let estimatedSPL = hearingDoseLevelDb
        let db = database
        let expectedGen = waveNLibraryGeneration
        Task { @MainActor [weak self] in
            guard let self else { return }
            if let updated = try? await db.recordHearingDoseExposure(addSeconds: slice, atSPLdB: estimatedSPL) {
                guard self.waveNLibraryGeneration == expectedGen else { return }
                self.playbackProgress.todayHearingDose = updated
                let shouldPublishToAppState: Bool
                if let current = self.todayHearingDose {
                    let dayRolledOver = current.dayKey != updated.dayKey
                    let nioshDelta = abs(updated.nioshDosePercent - current.nioshDosePercent)
                    let whoDelta = abs(updated.whoDosePercent - current.whoDosePercent)
                    shouldPublishToAppState = force || dayRolledOver || nioshDelta >= 0.1 || whoDelta >= 0.1
                } else {
                    shouldPublishToAppState = true
                }
                if shouldPublishToAppState {
                    self.todayHearingDose = updated
                }
            }
        }
    }

    // MARK: - 11. Track Marginalia & Annotated Folio

    public func refreshTrackMarginaliaForCurrentTrack() {
        guard let trackID = currentTrack?.id else {
            marginaliaLoadToken &+= 1
            trackMarginalia = []
            return
        }
        Task { await refreshTrackMarginalia(for: trackID) }
    }

    public func refreshTrackMarginalia(for trackID: UUID) async {
        marginaliaLoadToken &+= 1
        let expectedToken = marginaliaLoadToken
        let expectedGen = waveNLibraryGeneration
        let db = database
        let expectedDBID = ObjectIdentifier(db)
        let loaded = (try? await db.fetchTrackMarginalia(trackID: trackID)) ?? []
        guard !Task.isCancelled,
              waveNLibraryGeneration == expectedGen,
              ObjectIdentifier(database) == expectedDBID,
              marginaliaLoadToken == expectedToken else { return }
        if currentTrack?.id == trackID || selectedTrackIDs.contains(trackID) || trackMarginalia.first?.trackID == trackID {
            if self.trackMarginalia != loaded { self.trackMarginalia = loaded }
        }
    }

    @discardableResult
    public func addTrackMarginalia(
        trackID: UUID,
        timestampSeconds: Double,
        note: String,
        category: MarginaliaCategory = .listening,
        bookletPageIndex: Int? = nil
    ) async -> TrackMarginalia? {
        if let primary = primaryState {
            return await primary.addTrackMarginalia(
                trackID: trackID,
                timestampSeconds: timestampSeconds,
                note: note,
                category: category,
                bookletPageIndex: bookletPageIndex
            )
        }
        let trimmed = note.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        marginaliaLoadToken &+= 1
        let expectedToken = marginaliaLoadToken
        let expectedGen = waveNLibraryGeneration
        let db = database
        let expectedDBID = ObjectIdentifier(db)
        let item = TrackMarginalia(
            trackID: trackID,
            timestampSeconds: max(0.0, timestampSeconds),
            note: trimmed,
            category: category,
            bookletPageIndex: bookletPageIndex
        )
        do {
            try await db.upsertTrackMarginalia(item)
            guard !Task.isCancelled,
                  waveNLibraryGeneration == expectedGen,
                  ObjectIdentifier(database) == expectedDBID else {
                return item
            }
            guard let refreshed = try? await db.fetchTrackMarginalia(trackID: trackID),
                  !Task.isCancelled,
                  waveNLibraryGeneration == expectedGen,
                  ObjectIdentifier(database) == expectedDBID,
                  marginaliaLoadToken == expectedToken else {
                return item
            }
            if currentTrack?.id == trackID || selectedTrackIDs.contains(trackID) || trackMarginalia.allSatisfy({ $0.trackID == trackID }) {
                self.trackMarginalia = refreshed
            }
            return item
        } catch {
            if waveNLibraryGeneration == expectedGen && ObjectIdentifier(database) == expectedDBID {
                showToast(String(localized: "Marginalia Save Failed"), detail: error.plainText, isError: true)
            }
            return nil
        }
    }

    public func deleteTrackMarginalia(id: UUID, trackID: UUID, registerUndo: Bool = true) async {
        if let primary = primaryState {
            await primary.deleteTrackMarginalia(id: id, trackID: trackID, registerUndo: registerUndo)
            return
        }
        guard !isSwitchingLibrary else { return }
        marginaliaLoadToken &+= 1
        let expectedToken = marginaliaLoadToken
        let expectedGen = waveNLibraryGeneration
        let db = database
        let expectedDBID = ObjectIdentifier(db)
        let removed = (try? await db.fetchTrackMarginalia(trackID: trackID))?.first { $0.id == id }
        do {
            try await db.deleteTrackMarginalia(id: id)
            guard !Task.isCancelled,
                  !isSwitchingLibrary,
                  waveNLibraryGeneration == expectedGen,
                  ObjectIdentifier(database) == expectedDBID else {
                return
            }
            try await db.upsertSidecarTombstone(SidecarTombstone(
                entityKind: SidecarMergeEngine.EntityKind.marginalia,
                entityID: id.uuidString,
                deletedAt: Date(),
                trackID: trackID
            ))
            if registerUndo, let removed {
                registerLibraryUndo(String(localized: "Delete Note")) { state in
                    // Newer than its deletion, otherwise the next sync with an iPhone deletes it again.
                    var back = removed
                    back.updatedAt = (try? await state.database.takeBackDeletion(of: id.uuidString, entityKind: SidecarMergeEngine.EntityKind.marginalia)) ?? Date()
                    try? await state.database.upsertTrackMarginalia(back)
                    await state.refreshTrackMarginalia(for: trackID)
                } redo: { state in
                    await state.deleteTrackMarginalia(id: id, trackID: trackID, registerUndo: false)
                }
            }
            guard !Task.isCancelled,
                  waveNLibraryGeneration == expectedGen,
                  ObjectIdentifier(database) == expectedDBID else {
                return
            }
            guard let refreshed = try? await db.fetchTrackMarginalia(trackID: trackID),
                  !Task.isCancelled,
                  waveNLibraryGeneration == expectedGen,
                  ObjectIdentifier(database) == expectedDBID,
                  marginaliaLoadToken == expectedToken else {
                return
            }
            if currentTrack?.id == trackID || selectedTrackIDs.contains(trackID) || trackMarginalia.allSatisfy({ $0.trackID == trackID }) {
                self.trackMarginalia = refreshed
            }
        } catch {
            if waveNLibraryGeneration == expectedGen && ObjectIdentifier(database) == expectedDBID {
                showToast(String(localized: "Marginalia Delete Failed"), detail: error.plainText, isError: true)
            }
        }
    }

    public func exportTrackMarginaliaMarkdown(for track: Track, items: [TrackMarginalia]? = nil) async -> String {
        let resolvedItems: [TrackMarginalia]
        if let items {
            resolvedItems = items
        } else {
            resolvedItems = (try? await database.fetchTrackMarginalia(trackID: track.id)) ?? []
        }
        return MarginaliaExporter.markdown(track: track, items: resolvedItems)
    }

    public func exportTrackMarginaliaJSON(for track: Track, items: [TrackMarginalia]? = nil) async throws -> Data {
        let resolvedItems: [TrackMarginalia]
        if let items {
            resolvedItems = items
        } else {
            resolvedItems = (try? await database.fetchTrackMarginalia(trackID: track.id)) ?? []
        }
        return try MarginaliaExporter.jsonData(track: track, items: resolvedItems)
    }

    internal func rebuildCachedBookletAnchors() {
        cachedBookletAnchorsNextIndex = 0
        cachedBookletAnchorsLastElapsed = -1.0
        guard let trackID = currentTrack?.id, !trackMarginalia.isEmpty else {
            cachedBookletAnchorsTrackID = currentTrack?.id
            cachedSortedBookletAnchors = []
            return
        }
        cachedBookletAnchorsTrackID = trackID
        cachedSortedBookletAnchors = trackMarginalia
            .filter { $0.trackID == trackID && $0.category == .bookletAnchor && $0.bookletPageIndex != nil }
            .sorted { $0.timestampSeconds < $1.timestampSeconds }
    }

    private func checkBookletAnchorAutoJump(at elapsedSeconds: Double) {
        guard let track = currentTrack else { return }
        if cachedBookletAnchorsTrackID != track.id {
            rebuildCachedBookletAnchors()
        }
        guard !cachedSortedBookletAnchors.isEmpty else { return }
        if elapsedSeconds + 0.01 < cachedBookletAnchorsLastElapsed {
            cachedBookletAnchorsNextIndex = 0
        }
        let threshold = elapsedSeconds + 0.15
        while cachedBookletAnchorsNextIndex < cachedSortedBookletAnchors.count,
              cachedSortedBookletAnchors[cachedBookletAnchorsNextIndex].timestampSeconds <= threshold {
            cachedBookletAnchorsNextIndex += 1
        }
        cachedBookletAnchorsLastElapsed = elapsedSeconds
        guard cachedBookletAnchorsNextIndex > 0 else { return }
        let activeAnchor = cachedSortedBookletAnchors[cachedBookletAnchorsNextIndex - 1]
        guard activeAnchor.id != lastTriggeredBookletAnchorID,
              let pageIndex = activeAnchor.bookletPageIndex else {
            return
        }
        lastTriggeredBookletAnchorID = activeAnchor.id
        _ = DigitalBookletWindowController.navigateOpenBookletIfPresent(for: track, toPDFPageIndex: pageIndex)
    }

    // MARK: - 12. Vault Integrity Ledger (Decode Integrity & SHA-256)

    /// Loads the newest check of every track.
    public func refreshVaultLedgerEntries() async {
        if let primary = primaryState {
            await primary.refreshVaultLedgerEntries()
            return
        }
        let expectedGen = waveNLibraryGeneration
        let db = database
        let expectedDBID = ObjectIdentifier(db)
        let expectedScanOp = vaultScanOperationID
        vaultLedgerRefreshToken &+= 1
        let expectedRefreshToken = vaultLedgerRefreshToken
        let entries = (try? await db.fetchLatestVaultLedgerEntries()) ?? []
        guard !Task.isCancelled,
              waveNLibraryGeneration == expectedGen,
              ObjectIdentifier(database) == expectedDBID,
              vaultScanOperationID == expectedScanOp,
              vaultLedgerRefreshToken == expectedRefreshToken else { return }
        self.vaultLedgerEntries = entries
    }

    /// Checks up to `limit` tracks, starting with those never checked and then those checked longest ago.
    /// With `acceptingCurrentFiles` the files as they are now become the new reference.
    @discardableResult
    public func runVaultIntegrityScan(
        tracks targetTracks: [Track]? = nil,
        limit: Int = 200,
        acceptingCurrentFiles: Bool = false
    ) async -> [VaultLedgerEntry] {
        if let primary = primaryState {
            return await primary.runVaultIntegrityScan(
                tracks: targetTracks,
                limit: limit,
                acceptingCurrentFiles: acceptingCurrentFiles
            )
        }
        vaultIntegrityScanTask?.cancel()
        vaultScanOperationID &+= 1
        vaultLedgerRefreshToken &+= 1
        let operationID = vaultScanOperationID
        isRunningVaultIntegrityScan = true
        var songs = targetTracks ?? allTracks
        if targetTracks == nil, songs.isEmpty {
            // A large library is not in memory.
            songs = (try? await wholeLibraryTracks()) ?? []
            guard vaultScanOperationID == operationID else { return [] }
            if songs.isEmpty { songs = displayedTracks }
        }
        let sourceTracks = songs
        guard !sourceTracks.isEmpty else {
            isRunningVaultIntegrityScan = false
            vaultIntegrityScanProgress = nil
            vaultIntegrityScanTask = nil
            return []
        }

        vaultIntegrityScanProgress = (0, min(sourceTracks.count, max(1, limit)))
        let work = runningWork.begin(String(localized: "Checking files for damage…"), total: min(sourceTracks.count, max(1, limit)))
        let expectedGen = waveNLibraryGeneration
        let db = database
        let expectedDBID = ObjectIdentifier(db)

        let task = Task { @MainActor [weak self] () -> [VaultLedgerEntry] in
            defer {
                self?.runningWork.end(work)
                if let self,
                   self.waveNLibraryGeneration == expectedGen,
                   ObjectIdentifier(self.database) == expectedDBID,
                   self.vaultScanOperationID == operationID {
                    self.isRunningVaultIntegrityScan = false
                    self.vaultIntegrityScanProgress = nil
                    self.vaultIntegrityScanTask = nil
                }
            }
            let previousChecks = (try? await db.fetchLatestVaultLedgerEntries()) ?? []
            let batch = await Task.detached(priority: .utility) {
                Self.vaultScanBatch(from: sourceTracks, previousChecks: previousChecks, limit: limit)
            }.value
            var recorded: [VaultLedgerEntry] = []
            recorded.reserveCapacity(batch.count)

            for (idx, track) in batch.enumerated() {
                if Task.isCancelled { break }
                guard let self,
                      self.waveNLibraryGeneration == expectedGen,
                      ObjectIdentifier(self.database) == expectedDBID,
                      self.vaultScanOperationID == operationID else { break }
                var lastGood: VaultLedgerEntry?
                if !acceptingCurrentFiles {
                    lastGood = try? await db.fetchLastGoodVaultLedgerEntry(trackID: track.id)
                }
                let reference = lastGood
                let entry = await Task.detached(priority: .utility) {
                    Self.verifyTrackForVaultLedger(track, lastGood: reference)
                }.value
                if Task.isCancelled { break }
                guard self.waveNLibraryGeneration == expectedGen,
                      ObjectIdentifier(self.database) == expectedDBID,
                      self.vaultScanOperationID == operationID else { break }
                try? await db.upsertVaultLedgerEntry(entry)
                recorded.append(entry)
                if !Task.isCancelled,
                   self.waveNLibraryGeneration == expectedGen,
                   ObjectIdentifier(self.database) == expectedDBID,
                   self.vaultScanOperationID == operationID {
                    self.vaultIntegrityScanProgress = (idx + 1, batch.count)
                    work.set(done: idx + 1, total: batch.count)
                }
            }

            // After Stop, too: what was checked until then is stored and belongs into the list.
            if let self,
               self.waveNLibraryGeneration == expectedGen,
               ObjectIdentifier(self.database) == expectedDBID,
               self.vaultScanOperationID == operationID {
                let refreshed = (try? await db.fetchLatestVaultLedgerEntries()) ?? recorded
                if self.waveNLibraryGeneration == expectedGen,
                   ObjectIdentifier(self.database) == expectedDBID,
                   self.vaultScanOperationID == operationID {
                    self.vaultLedgerEntries = refreshed
                }
            }
            return recorded
        }
        runningWork.whenStopped(work) { task.cancel() }
        vaultIntegrityScanTask = Task {
            await withTaskCancellationHandler {
                _ = await task.value
            } onCancel: {
                task.cancel()
            }
        }
        return await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
    }

    /// The tracks to check next: never checked first, then the ones checked longest ago.
    nonisolated static func vaultScanBatch(
        from tracks: [Track],
        previousChecks: [VaultLedgerEntry],
        limit: Int
    ) -> [Track] {
        var lastChecked: [UUID: Date] = [:]
        for entry in previousChecks {
            lastChecked[entry.trackID] = max(entry.verifiedAt, lastChecked[entry.trackID] ?? .distantPast)
        }
        let checkedAt: [Date] = tracks.map { lastChecked[$0.id] ?? .distantPast }
        let order: [Int] = tracks.indices.sorted { lhs, rhs in
            if checkedAt[lhs] != checkedAt[rhs] { return checkedAt[lhs] < checkedAt[rhs] }
            return lhs < rhs
        }
        return order.prefix(max(1, limit)).map { tracks[$0] }
    }

    /// Compares a file that decodes cleanly with the last good check of the same track.
    nonisolated static func compareWithLastGoodCheck(
        filePath: String,
        fileSHA256: String?,
        decodedPCMSHA256: String?,
        lastGood: VaultLedgerEntry?
    ) -> (status: VaultVerificationStatus, detail: String)? {
        VaultCheck.compare(
            fileSHA256: fileSHA256,
            decodedPCMSHA256: decodedPCMSHA256,
            lastGood: lastGood,
            sameLocation: lastGood?.filePath == filePath
        )
    }

    /// True when the file itself is fine but is not the file that was checked before.
    nonisolated static func isVaultChange(_ entry: VaultLedgerEntry) -> Bool {
        VaultCheck.isChange(entry)
    }

    private nonisolated static func verifyTrackForVaultLedger(
        _ track: Track,
        lastGood: VaultLedgerEntry?
    ) -> VaultLedgerEntry {
        let url = URL(fileURLWithPath: track.filePath)
        guard FileManager.default.fileExists(atPath: url.path) else {
            return VaultLedgerEntry(
                trackID: track.id,
                filePath: track.filePath,
                verifiedAt: Date(),
                flacMD5Valid: nil,
                sha256Hex: nil,
                decodedPCMSHA256: nil,
                status: .missing,
                detail: String(localized: "File not found on disk")
            )
        }

        let fileSHA256 = computeFileSHA256(url: url)
        let integrity = AudioIntegrityVerifier.verify(track: track)
        var detail = integrity.detail

        let decodedPCMSHA256 = computeDecodedPCMSHA256(track: track)
        var isChange = false
        let status: VaultVerificationStatus
        switch integrity.status {
        case .verified:
            if let comparison = compareWithLastGoodCheck(
                filePath: track.filePath,
                fileSHA256: fileSHA256,
                decodedPCMSHA256: decodedPCMSHA256,
                lastGood: lastGood
            ) {
                status = comparison.status
                detail = comparison.detail
                isChange = status == .mismatch
            } else {
                status = .verified
            }
        case .warning, .corrupt:
            status = .mismatch
        case .missing:
            status = .missing
        }

        return VaultLedgerEntry(
            trackID: track.id,
            filePath: track.filePath,
            verifiedAt: Date(),
            flacMD5Valid: isChange ? true : nil,
            sha256Hex: fileSHA256,
            decodedPCMSHA256: decodedPCMSHA256,
            status: status,
            detail: detail
        )
    }

    private nonisolated static func computeFileSHA256(url: URL) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        var hasher = SHA256()
        while true {
            // A read error must not produce the checksum of half a file.
            guard let chunk = try? handle.readChunk(upToCount: 262_144) else { return nil }
            if chunk.isEmpty { break }
            hasher.update(data: chunk)
        }
        let digest = hasher.finalize()
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    private nonisolated static func computeDecodedPCMSHA256(track: Track) -> String? {
        guard let decoder = try? AudioDecoderFactory.open(track: track) else { return nil }
        defer { decoder.close() }
        let channels = max(1, decoder.format.channels)
        let chunkFrames = 8_192
        var buf = [Float](repeating: 0, count: chunkFrames * channels)
        var hasher = SHA256()
        var totalFrames: Int64 = 0
        while true {
            let read: Int
            do {
                read = try buf.withUnsafeMutableBufferPointer { ptr in
                    try decoder.readFrames(into: ptr.baseAddress!, maxFrames: chunkFrames)
                }
            } catch {
                // Never treat a decode read failure as clean EOF.
                return nil
            }
            if read <= 0 {
                break
            }
            buf.withUnsafeBytes { raw in
                let byteCount = read * channels * MemoryLayout<Float>.size
                hasher.update(bufferPointer: UnsafeRawBufferPointer(start: raw.baseAddress, count: byteCount))
            }
            totalFrames += Int64(read)
        }
        guard totalFrames > 0 else { return nil }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    // MARK: - 13. Travel Vault Budget Planner

    public func updateTravelVaultPolicy(_ policy: TravelVaultBudgetPolicy) {
        if let primary = primaryState {
            primary.updateTravelVaultPolicy(policy)
            return
        }
        travelVaultPolicy = policy
        if let data = try? JSONEncoder().encode(policy) {
            UserDefaults.standard.set(data, forKey: WaveNDefaultsKey.travelVaultPolicyJSON)
        }
    }

    public func computeTravelVaultPlan(tracks: [Track]? = nil) -> TravelVaultPlan {
        let pool = (tracks ?? allTracks).filter { !$0.isOffline }
        return TravelVaultPlanner.plan(tracks: pool, policy: travelVaultPolicy)
    }

    // MARK: - 14. Custom Formatted "Copy Track Info" (⇧⌘C)

    public nonisolated static func formattedTrackInfo(
        for tracks: [Track],
        format: TrackCopyFormat
    ) -> String {
        guard !tracks.isEmpty else { return "" }
        switch format {
        case .artistTitleSpec:
            return tracks.map { track in
                let artist = track.artistDisplay.isEmpty ? String(localized: "Unknown Artist") : track.artistDisplay
                var specParts: [String] = [track.formatBadge]
                if let dr = track.dynamicRangeDR {
                    specParts.append("DR\(dr)")
                }
                return "\(artist) – \(track.displayTitle) [\(specParts.joined(separator: " · "))]"
            }.joined(separator: "\n")

        case .markdownTracklist:
            return tracks.enumerated().map { idx, track in
                let artist = track.artistDisplay.isEmpty ? String(localized: "Unknown Artist") : track.artistDisplay
                let dur = SonoKeepFormatters.duration(track.effectiveDurationSeconds)
                let dr = track.dynamicRangeDR.map { " · DR\($0)" } ?? ""
                return "\(idx + 1). **\(track.displayTitle)** — \(artist) (`\(track.formatBadge)\(dr)` · \(dur))"
            }.joined(separator: "\n")

        case .tabSeparated:
            let header = ["Artist", "Title", "Album", "Year", "Format", "DR", "Duration"].joined(separator: "\t")
            let rows = tracks.map { track in
                [
                    track.artistDisplay,
                    track.displayTitle,
                    track.album,
                    track.year.map(String.init) ?? "",
                    track.formatBadge,
                    track.dynamicRangeDR.map { "DR\($0)" } ?? "",
                    SonoKeepFormatters.duration(track.effectiveDurationSeconds)
                ].joined(separator: "\t")
            }
            return ([header] + rows).joined(separator: "\n")
        }
    }

    /// The selected songs, or the one that plays when none is selected.
    public func copySelectedTrackInfo(format: TrackCopyFormat = .artistTitleSpec) async {
        copyTrackInfo(tracks: await completeSelectedTracks(), format: format)
    }

    public func copyTrackInfo(tracks: [Track]? = nil, format: TrackCopyFormat = .artistTitleSpec) {
        let resolved: [Track]
        if let tracks, !tracks.isEmpty {
            resolved = tracks
        } else if !selectedTracks.isEmpty {
            resolved = selectedTracks
        } else if let current = currentTrack {
            resolved = [current]
        } else {
            return
        }
        let text = Self.formattedTrackInfo(for: resolved, format: format)
        guard !text.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        showToast(String(localized: "Copied Track Info"), detail: "\(countText(resolved.count, "track")) · \(format.displayName)")
    }

    // MARK: - 15. Scratch "Play Without Importing" (Option-Drop)

    public func playScratchURLsWithoutImporting(_ urls: [URL]) async {
        if let primary = primaryState {
            await primary.playScratchURLsWithoutImporting(urls)
            return
        }
        let audioURLs = urls.filter { url in
            url.isFileURL && AudioFormat.isSupportedInCurrentBuild(fileExtension: url.pathExtension)
        }
        guard !audioURLs.isEmpty else { return }

        let parsedTracks: [Track] = await Task.detached(priority: .userInitiated) {
            var list: [Track] = []
            for url in audioURLs {
                if let (track, _) = try? MetadataIO.readTrack(at: url, sourceID: nil) {
                    list.append(track)
                }
            }
            return list
        }.value

        guard !parsedTracks.isEmpty else {
            showToast(String(localized: "Scratch Playback"), detail: String(localized: "Could not read dropped audio files."), isError: true)
            return
        }

        for track in parsedTracks {
            scratchTracksByID[track.id] = track
            cacheResolvedTrack(track)
        }
        let metaMap = tracksByID(including: parsedTracks)
        queueManager.replaceQueue(parsedTracks.map(\.id), startAt: 0, tracksByID: metaMap, preserveOrder: true)
        syncQueueSnapshot()
        await startPlaybackOfCurrentQueueTrack(ignoreSavedResume: true)
        showToast(
            String(localized: "Playing Without Importing"),
            detail: parsedTracks.count == 1 ? parsedTracks[0].displayTitle : String(localized: "\(parsedTracks.count) scratch tracks")
        )
    }

    // MARK: - 16. Live In-Panel Lyrics Sync Offset Nudge

    public func nudgeLyricsSyncOffset(byMilliseconds ms: Int) {
        if let primary = primaryState {
            primary.nudgeLyricsSyncOffset(byMilliseconds: ms)
            return
        }
        let next = lyricsSyncOffsetSeconds + (Double(ms) / 1000.0)
        lyricsSyncOffsetSeconds = max(-30.0, min(30.0, (next * 1000.0).rounded() / 1000.0))
    }

    public func resetLyricsSyncOffset() {
        if let primary = primaryState {
            primary.resetLyricsSyncOffset()
            return
        }
        lyricsSyncOffsetSeconds = 0.0
    }

    // MARK: - 17. StudioLink Remote Telemetry & Control + SKS3 Sidecar Sync Helpers

    /// Acquires a lightweight `AudioTelemetryTap.distributor` observer while Studio Link meters are polled,
    /// releasing automatically after 5 seconds of idle time or on library switch / teardown (M2).
    public func noteStudioLinkMeterActivity(idleTimeoutNanoseconds: UInt64 = 5_000_000_000) {
        if let primary = primaryState {
            primary.noteStudioLinkMeterActivity(idleTimeoutNanoseconds: idleTimeoutNanoseconds)
            return
        }
        guard !isSwitchingLibrary else { return }
        let expectedGen = waveNLibraryGeneration
        if studioLinkTelemetryToken == nil {
            let distributor = playbackEngine.telemetryTap.distributor
            studioLinkTelemetryDistributor = distributor
            studioLinkTelemetryToken = distributor.addObserver { _ in }
        }
        studioLinkTelemetryIdleTask?.cancel()
        studioLinkTelemetryIdleTask = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(nanoseconds: max(10_000_000, idleTimeoutNanoseconds))
            } catch {
                return
            }
            guard !Task.isCancelled, let self, self.waveNLibraryGeneration == expectedGen else { return }
            self.releaseStudioLinkTelemetrySubscription()
        }
    }

    public func releaseStudioLinkTelemetrySubscription() {
        if let primary = primaryState {
            primary.releaseStudioLinkTelemetrySubscription()
            return
        }
        studioLinkTelemetryIdleTask?.cancel()
        studioLinkTelemetryIdleTask = nil
        if let token = studioLinkTelemetryToken {
            let distributor = studioLinkTelemetryDistributor ?? playbackEngine.telemetryTap.distributor
            distributor.removeObserver(token)
            studioLinkTelemetryToken = nil
        }
        studioLinkTelemetryDistributor = nil
    }

    /// Deletes an album note from `albumNotesStore` and records an SKS3 tombstone so stale peers never resurrect it (C2).
    public func deleteAlbumNote(forKey albumKey: String) async throws {
        if let primary = primaryState {
            try await primary.deleteAlbumNote(forKey: albumKey)
            return
        }
        guard !isSwitchingLibrary else {
            throw CancellationError()
        }
        let capturedDB = database
        let capturedNotesStore = albumNotesStore
        let expectedGen = activeLibraryGeneration
        let expectedWaveNGen = waveNLibraryGeneration
        let expectedDBID = ObjectIdentifier(capturedDB)
        let deletedNoteDate = await capturedNotesStore.note(forKey: albumKey)?.updatedAt
        try await capturedNotesStore.delete(forKey: albumKey)
        guard !Task.isCancelled,
              !isSwitchingLibrary,
              activeLibraryGeneration == expectedGen,
              waveNLibraryGeneration == expectedWaveNGen,
              ObjectIdentifier(database) == expectedDBID else {
            throw CancellationError()
        }
        try await capturedDB.upsertSidecarTombstone(SidecarTombstone(
            entityKind: SidecarMergeEngine.EntityKind.albumNote,
            entityID: albumKey,
            deletedAt: SyncMergeEngine.nextMonotonicTimestamp(after: deletedNoteDate),
            albumKey: albumKey
        ))
    }

    public func makeStudioLinkMeterPayload(controlAck: StudioLinkControlAck? = nil) -> StudioLinkMeterPayload {
        if let primary = primaryState {
            return primary.makeStudioLinkMeterPayload(controlAck: controlAck)
        }
        noteStudioLinkMeterActivity()
        let telemetry = isBlindTestRunning
            ? AudioTelemetryFrame.unavailable(reason: String(localized: "Hidden during a blind test"))
            : playbackEngine.telemetryTap.distributor.latestSnapshot
        // As in the remote control: the song that was paused for the radio is not what is heard.
        let isRadio = isRadioPlayingInMenuBar
        let track = isRadio ? nil : currentTrack
        // The phone asks 30 times a second, and each list is over a dozen questions to macOS for every output.
        let liveDevices = studioLinkOutputs.list(fresh: controlAck != nil) { playbackEngine.deviceManager.enumerateOutputDevices() }
        let devices = liveDevices.isEmpty ? outputDevices : liveDevices
        let resolvedActiveDevice = activeOutputDevice ?? playbackEngine.activeOutputDevice ?? devices.first(where: \.isDefault) ?? devices.first
        let currentUID = resolvedActiveDevice?.uid
        let availableOutputs = devices.map { device in
            StudioLinkOutputDevice(
                uid: device.uid,
                name: device.name,
                isActive: device.uid == currentUID
            )
        }
        let activeRate: Double
        if telemetry.isAvailable && telemetry.sampleRate > 0 {
            activeRate = telemetry.sampleRate
        } else if let devRate = resolvedActiveDevice?.nominalSampleRate, devRate > 0 {
            activeRate = devRate
        } else {
            activeRate = Double(track?.sampleRate ?? 44_100)
        }
        return StudioLinkMeterPayload(
            leftRMSdBFS: telemetry.isAvailable ? Double(telemetry.leftRMSdBFS) : -120.0,
            rightRMSdBFS: telemetry.isAvailable ? Double(telemetry.rightRMSdBFS) : -120.0,
            leftPeakdBFS: telemetry.isAvailable ? Double(telemetry.leftLinkPeakDBFS) : -120.0,
            rightPeakdBFS: telemetry.isAvailable ? Double(telemetry.rightLinkPeakDBFS) : -120.0,
            momentaryLUFS: telemetry.isAvailable ? Double(telemetry.momentaryLUFS) : -70.0,
            shortTermLUFS: telemetry.isAvailable ? Double(telemetry.shortTermLUFS) : -70.0,
            integratedLUFS: telemetry.isAvailable ? Double(telemetry.integratedLUFS) : -70.0,
            correlation: telemetry.isAvailable ? Double(telemetry.phaseCorrelation) : 1.0,
            clippedSampleCount: Int(min(UInt64(Int.max), clippingMetrics.clippedSampleCount)),
            sampleRateHz: activeRate,
            bitDepth: track?.storedBitDepth ?? 0,
            outputDeviceName: resolvedActiveDevice?.name ?? String(localized: "System Output"),
            isBitPerfect: signalPath.badge == .bitPerfect,
            trackTitle: track?.displayTitle ?? (isRadio ? internetRadioPlayer.shownTitle : nil) ?? "",
            artistName: track?.artistDisplay ?? (isRadio ? internetRadioPlayer.shownArtist : ""),
            albumName: track?.album ?? "",
            currentTimeSeconds: isRadio ? 0 : playbackProgress.currentTimeSeconds,
            durationSeconds: isRadio ? 0 : max(playbackProgress.durationSeconds, track?.effectiveDurationSeconds ?? 0),
            isPlaying: isRadio || playbackStatus == .playing,
            updatedAt: Date(),
            availableOutputs: availableOutputs,
            currentOutputUID: currentUID,
            isEQBypassed: !playbackEngine.equalizer.isEnabled,
            volumeLinear: Double(playbackEngine.volume),
            controlAck: controlAck
        )
    }

    public func applyStudioLinkControlCommand(_ command: StudioLinkControlCommand) async -> StudioLinkMeterPayload {
        if let primary = primaryState {
            return await primary.applyStudioLinkControlCommand(command)
        }
        guard !isSwitchingLibrary else {
            return StudioLinkMeterPayload(
                controlAck: StudioLinkControlAck(
                    accepted: false,
                    errorMessage: String(localized: "Library switch in progress.")
                )
            )
        }
        let expectedGen = waveNLibraryGeneration
        let expectedDBID = ObjectIdentifier(database)

        switch command.action {
        case .play:
            await handlePlay()
        case .pause:
            await handlePause()
        case .togglePlayPause:
            await handlePlayPause()
        case .next:
            await nextTrack()
        case .previous:
            await previousTrack()
        case .stop:
            await handleStop()
        case .seek:
            guard let seconds = command.doubleValue, seconds.isFinite, seconds >= 0 else {
                return makeStudioLinkMeterPayload(
                    controlAck: StudioLinkControlAck(accepted: false, errorMessage: String(localized: "Invalid seek position."))
                )
            }
            seek(to: seconds)
        case .setVolume:
            guard let vol = command.doubleValue, vol.isFinite else {
                return makeStudioLinkMeterPayload(
                    controlAck: StudioLinkControlAck(accepted: false, errorMessage: String(localized: "Invalid volume value."))
                )
            }
            isMuted = false
            setVolume(Float(max(0.0, min(1.0, vol))))
        case .selectOutputDevice:
            guard let requestedUID = command.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !requestedUID.isEmpty else {
                return makeStudioLinkMeterPayload(
                    controlAck: StudioLinkControlAck(accepted: false, errorMessage: String(localized: "Output device not available"))
                )
            }
            let liveDevices = playbackEngine.deviceManager.enumerateOutputDevices()
            let candidates = liveDevices.isEmpty ? outputDevices : liveDevices
            guard let device = candidates.first(where: { $0.uid == requestedUID }) else {
                return makeStudioLinkMeterPayload(
                    controlAck: StudioLinkControlAck(accepted: false, errorMessage: String(localized: "Output device not available"))
                )
            }
            let settings = preferences.perDeviceAudioSettings[device.uid] ?? PerDeviceAudioSettings(deviceUID: device.uid)
            do {
                try playbackEngine.selectOutputDevice(uid: device.uid, settings: settings)
                self.activeOutputDevice = device
                noteChosenOutput(device)
                if !liveDevices.isEmpty {
                    self.outputDevices = liveDevices
                }
                recomputeAutoEQRouting()
                showToast(String(localized: "Audio Output"), detail: device.name)
            } catch {
                return makeStudioLinkMeterPayload(
                    controlAck: StudioLinkControlAck(accepted: false, errorMessage: error.plainText)
                )
            }
        case .toggleEQBypass:
            guard !playbackEngine.protectedOutputDSPStatus.isBypassed else {
                return makeStudioLinkMeterPayload(
                    controlAck: StudioLinkControlAck(
                        accepted: false,
                        errorMessage: String(localized: "EQ is bypassed during bit-perfect/protected output.")
                    )
                )
            }
            // The switch on the phone says what it wants. Its own state can be older than a change made on this Mac.
            setEqualizerMasterEnabled(command.doubleValue.map { $0 < 0.5 } ?? !playbackEngine.equalizer.isEnabled)
        case .requestHandoff:
            break
        }

        guard !isSwitchingLibrary,
              waveNLibraryGeneration == expectedGen,
              ObjectIdentifier(database) == expectedDBID else {
            return StudioLinkMeterPayload(
                controlAck: StudioLinkControlAck(
                    accepted: false,
                    errorMessage: String(localized: "Mac switched libraries during control command.")
                )
            )
        }
        return makeStudioLinkMeterPayload(
            controlAck: StudioLinkControlAck(accepted: true, activeTrackID: currentTrack?.id)
        )
    }

    public func applyStudioLinkHandoff(_ incoming: StudioLinkHandoffPayload) async -> StudioLinkHandoffPayload {
        if let primary = primaryState {
            return await primary.applyStudioLinkHandoff(incoming)
        }
        let hostName = Host.current().localizedName ?? "SonoKeep Mac"
        guard !isSwitchingLibrary else {
            return StudioLinkHandoffPayload(
                originDeviceName: hostName,
                controlAck: StudioLinkControlAck(accepted: false, errorMessage: String(localized: "Library switch in progress."))
            )
        }
        let capturedDB = database
        let expectedGen = waveNLibraryGeneration
        let expectedDBID = ObjectIdentifier(capturedDB)

        guard !incoming.queueTrackIDs.isEmpty else {
            // Pull-handoff query from iOS ("Hand Off to This Device"): return Mac's current queue.
            return StudioLinkHandoffPayload(
                originDeviceName: hostName,
                queueTrackIDs: queueTrackIDs,
                currentIndex: queuePlaceToKeep.index,
                positionSeconds: queuePlaceToKeep.seconds,
                isPlaying: playbackStatus == .playing,
                albumSessionAlbumKey: activeAlbumSessionTracker?.albumKey,
                capturedAt: Date(),
                controlAck: StudioLinkControlAck(
                    accepted: !queueTrackIDs.isEmpty,
                    errorMessage: queueTrackIDs.isEmpty ? String(localized: "Mac queue is empty.") : nil,
                    activeTrackID: currentTrack?.id
                )
            )
        }

        let requestedActiveID: UUID?
        let targetOccurrenceIndex: Int
        if incoming.currentIndex >= 0 && incoming.currentIndex < incoming.queueTrackIDs.count {
            let activeID = incoming.queueTrackIDs[incoming.currentIndex]
            requestedActiveID = activeID
            targetOccurrenceIndex = incoming.queueTrackIDs[..<incoming.currentIndex]
                .reduce(0) { $0 + ($1 == activeID ? 1 : 0) }
        } else {
            requestedActiveID = incoming.queueTrackIDs.first
            targetOccurrenceIndex = 0
        }

        var seenTrackIDs = Set<UUID>()
        let uniqueTrackIDs = incoming.queueTrackIDs.filter { seenTrackIDs.insert($0).inserted }

        let fetched: [Track]
        do {
            fetched = try await capturedDB.fetchTracks(ids: uniqueTrackIDs, includeBlobs: true)
        } catch {
            return StudioLinkHandoffPayload(
                originDeviceName: hostName,
                controlAck: StudioLinkControlAck(accepted: false, errorMessage: error.plainText)
            )
        }

        guard !Task.isCancelled,
              !isSwitchingLibrary,
              waveNLibraryGeneration == expectedGen,
              ObjectIdentifier(database) == expectedDBID else {
            return StudioLinkHandoffPayload(
                originDeviceName: hostName,
                controlAck: StudioLinkControlAck(accepted: false, errorMessage: String(localized: "Mac switched libraries during handoff."))
            )
        }

        let byID = Dictionary(fetched.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let resolved = incoming.queueTrackIDs.compactMap { id -> Track? in
            guard let track = byID[id], !track.isOffline else { return nil }
            return track
        }
        guard !resolved.isEmpty else {
            return StudioLinkHandoffPayload(
                originDeviceName: hostName,
                queueTrackIDs: queueTrackIDs,
                currentIndex: queuePlaceToKeep.index,
                positionSeconds: queuePlaceToKeep.seconds,
                isPlaying: playbackStatus == .playing,
                albumSessionAlbumKey: activeAlbumSessionTracker?.albumKey,
                capturedAt: Date(),
                controlAck: StudioLinkControlAck(
                    accepted: false,
                    errorMessage: String(localized: "None of the handoff tracks exist in this Mac library.")
                )
            )
        }

        // Resolve the active track strictly by exact (trackID, occurrenceIndex) so repeated tracks
        // in the queue land on the exact requested occurrence before falling back to last match / bounded index.
        let startIdx: Int
        if let requestedActiveID {
            let matchingIndices = resolved.indices.filter { resolved[$0].id == requestedActiveID }
            if targetOccurrenceIndex < matchingIndices.count {
                startIdx = matchingIndices[targetOccurrenceIndex]
            } else if let lastMatch = matchingIndices.last {
                startIdx = lastMatch
            } else {
                startIdx = max(0, min(resolved.count - 1, incoming.currentIndex))
            }
        } else {
            startIdx = max(0, min(resolved.count - 1, incoming.currentIndex))
        }
        let resolvedActiveTrackID = resolved[startIdx].id

        await playTracksInternal(resolved, startAt: startIdx, preserveAutoDJSeed: false, preserveOrder: true)

        guard !Task.isCancelled,
              !isSwitchingLibrary,
              waveNLibraryGeneration == expectedGen,
              ObjectIdentifier(database) == expectedDBID else {
            return StudioLinkHandoffPayload(
                originDeviceName: hostName,
                controlAck: StudioLinkControlAck(accepted: false, errorMessage: String(localized: "Mac switched libraries during handoff."))
            )
        }

        // The song could not be started here, for example because its drive is gone. The phone then goes on playing.
        if incoming.isPlaying, playbackEngine.status == .stopped {
            return StudioLinkHandoffPayload(originDeviceName: hostName, controlAck: StudioLinkControlAck(accepted: false))
        }

        // The place belongs to the song of the phone. When this Mac does not have it, another one starts, from its beginning.
        if incoming.positionSeconds > 0.5, resolvedActiveTrackID == requestedActiveID {
            seek(to: incoming.positionSeconds)
        }
        if !incoming.isPlaying && playbackStatus == .playing {
            playbackEngine.pause()
        }

        return StudioLinkHandoffPayload(
            originDeviceName: hostName,
            queueTrackIDs: queueTrackIDs,
            currentIndex: queueCurrentIndex ?? startIdx,
            positionSeconds: playbackProgress.currentTimeSeconds,
            isPlaying: playbackStatus == .playing,
            albumSessionAlbumKey: activeAlbumSessionTracker?.albumKey,
            capturedAt: Date(),
            controlAck: StudioLinkControlAck(accepted: true, activeTrackID: resolvedActiveTrackID)
        )
    }

    public func mergeAndExportSKS3SidecarBundle(
        _ incoming: SKS3SidecarBundle,
        originDeviceID: String,
        allowedTrackIDs: Set<UUID>? = nil,
        allowedAlbumKeys: Set<String>? = nil,
        includeLibraryWideRecords: Bool? = nil
    ) async throws -> SKS3SidecarBundle {
        if let primary = primaryState {
            return try await primary.mergeAndExportSKS3SidecarBundle(
                incoming,
                originDeviceID: originDeviceID,
                allowedTrackIDs: allowedTrackIDs,
                allowedAlbumKeys: allowedAlbumKeys,
                includeLibraryWideRecords: includeLibraryWideRecords
            )
        }
        // C1: Capture bound DB, notesStore, generation, and DB identity BEFORE any await!
        guard !isSwitchingLibrary else {
            throw CancellationError()
        }
        let capturedDB = database
        let capturedNotesStore = albumNotesStore
        let expectedGen = waveNLibraryGeneration
        let expectedDBID = ObjectIdentifier(capturedDB)
        let includeLibraryWide = includeLibraryWideRecords ?? (allowedTrackIDs == nil && allowedAlbumKeys == nil)

        func verifyActiveLibraryUnchanged() throws {
            guard !Task.isCancelled,
                  !self.isSwitchingLibrary,
                  self.waveNLibraryGeneration == expectedGen,
                  ObjectIdentifier(self.database) == expectedDBID else {
                throw CancellationError()
            }
        }

        // Read complete local sidecar bundle strictly from capturedDB and capturedNotesStore BEFORE filtering incoming,
        // so scoped tombstone filtering knows every authorized local entity ID per kind.
        let localNotes = await capturedNotesStore.allNotes()
        try verifyActiveLibraryUnchanged()
        let localBundle = try await capturedDB.fetchLocalSidecarBundle(
            originDeviceID: originDeviceID,
            albumNotes: localNotes,
            // A phone that was here before gets the plays that came since then.
            playsAfter: try await capturedDB.lastPlay(ofMark: incoming.knownMark, trackIDs: allowedTrackIDs)
        )
        try verifyActiveLibraryUnchanged()

        // H1 + Astra Bug B: Enforce peer sync scope & authorized entity IDs on incoming bundle before merging.
        // C2 + H2: Timestamp-precedence, union-link, tombstone-honoring, play-event-dedup merge.
        // With a long listening history this takes a while, and every sync of a phone would stop the windows for that time.
        let (allowedByKind, merged) = await Task.detached(priority: .userInitiated) {
            let allowedByKind = SidecarMergeEngine.allowedEntityIDsByKind(
                from: localBundle,
                allowedTrackIDs: allowedTrackIDs,
                allowedAlbumKeys: allowedAlbumKeys
            )
            let scopedIncoming = SidecarMergeEngine.filter(
                bundle: incoming,
                allowedTrackIDs: allowedTrackIDs,
                allowedAlbumKeys: allowedAlbumKeys,
                includeLibraryWideRecords: includeLibraryWide,
                allowedEntityIDsByKind: allowedByKind
            )
            return (allowedByKind, SidecarMergeEngine.merge(local: localBundle, incoming: scopedIncoming))
        }.value

        if let hook = onBeforeSidecarMergeApplyForTesting {
            await hook()
        }
        // C1: Re-verify active library BEFORE any write commits!
        try verifyActiveLibraryUnchanged()

        // C2: Atomic single-transaction scoped SQLite apply (propagates errors; never try?).
        try await capturedDB.applyMergedSidecarBundle(
            merged,
            allowedTrackIDs: allowedTrackIDs,
            allowedAlbumKeys: allowedAlbumKeys,
            includeLibraryWideRecords: includeLibraryWide
        )
        try verifyActiveLibraryUnchanged()

        // C2 + P0 #3: Timestamp-precedence, tombstone-honoring, case-variant-deduplicating merge against capturedNotesStore.
        let normalizedAllowedAlbumKeys: Set<String>? = allowedAlbumKeys.map { keys in
            Set(keys.map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() })
        }
        var existingNotesListByNormKey: [String: [AlbumNoteRecord]] = [:]
        for existingNote in localNotes {
            let normKey = existingNote.albumKey.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            existingNotesListByNormKey[normKey, default: []].append(existingNote)
        }
        let existingNotesByNormKey = Dictionary(
            localNotes.map { ($0.albumKey.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), $0) },
            uniquingKeysWith: { lhs, rhs in lhs.updatedAt >= rhs.updatedAt ? lhs : rhs }
        )
        let mergedNotesByNormKey = Dictionary(
            merged.albumNotes.map { ($0.albumKey.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), $0) },
            uniquingKeysWith: { lhs, rhs in lhs.updatedAt >= rhs.updatedAt ? lhs : rhs }
        )
        for (normKey, existingList) in existingNotesListByNormKey where mergedNotesByNormKey[normKey] == nil {
            if let normalizedAllowedAlbumKeys, !normalizedAllowedAlbumKeys.contains(normKey) {
                continue
            }
            for existingNote in existingList {
                // What was written here since the notes were read is newer, and goes to the phone at its next sync.
                guard await capturedNotesStore.note(forKey: existingNote.albumKey) == existingNote else { continue }
                try verifyActiveLibraryUnchanged()
                try await capturedNotesStore.delete(forKey: existingNote.albumKey)
            }
        }
        for note in merged.albumNotes {
            let normKey = note.albumKey.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if let normalizedAllowedAlbumKeys, !normalizedAllowedAlbumKeys.contains(normKey) {
                continue
            }
            let existing = existingNotesByNormKey[normKey]
            let staleVariants = (existingNotesListByNormKey[normKey] ?? []).filter { $0.albumKey != note.albumKey }
            let shouldSave = existing == nil
                || (existing != note && note.updatedAt >= (existing?.updatedAt ?? .distantPast))
                || !staleVariants.isEmpty
            if shouldSave, await capturedNotesStore.note(forKey: existing?.albumKey ?? note.albumKey) == existing {
                for variant in staleVariants {
                    try verifyActiveLibraryUnchanged()
                    try await capturedNotesStore.delete(forKey: variant.albumKey)
                }
                try verifyActiveLibraryUnchanged()
                _ = try await capturedNotesStore.save(note)
            }
        }
        try verifyActiveLibraryUnchanged()

        // Refresh Mac UI state only while bound library is still active.
        await refreshWaveNDatabaseState()
        try verifyActiveLibraryUnchanged()

        // H1 + Astra Bug B: Filter outgoing merged bundle strictly against the authenticated peer's sync scope.
        var exportBundle = merged
        exportBundle.originDeviceID = originDeviceID
        return SidecarMergeEngine.filter(
            bundle: exportBundle,
            allowedTrackIDs: allowedTrackIDs,
            allowedAlbumKeys: allowedAlbumKeys,
            includeLibraryWideRecords: includeLibraryWide,
            allowedEntityIDsByKind: allowedByKind
        )
    }

    // MARK: - Wave N Navigation Shortcuts

    public func openNightContourAndClipping() {
        eqConsoleTab = .dspLab
        navigate(to: .eqAndDSP)
    }

    public func openToneConsoleAndEarMatch() {
        eqConsoleTab = .equalizer
        navigate(to: .eqAndDSP)
    }

    public func openPressingForensics() {
        isPressingForensicsPresented = true
    }

    public func openAnnotatedFolio() {
        refreshTrackMarginaliaForCurrentTrack()
        showAnnotatedFolioPopover = true
    }
}

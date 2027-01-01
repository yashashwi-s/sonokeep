import AppKit
import Combine
import Foundation
import SwiftUI
import UniformTypeIdentifiers
import SonoKeepCore
import SonoKeepMetadata
import SonoKeepAudio
import SonoKeepIntegrations
import SonoKeepSync

@MainActor
extension AppState {
    // MARK: - SonoKeep v2 Helpers (Layouts, Text Size, Resume, Spectrogram, Radio, Booklet, Devices)

    public func enterNowPlaying() {
        guard !isInNowPlaying else { return }
        runGuardingUnsavedInspectorChanges { [weak self] in
            self?.commitEnterNowPlaying()
        }
    }

    func commitEnterNowPlaying() {
        guard !isInNowPlaying else { return }
        nowPlayingReturnSnapshot = NowPlayingReturnSnapshot(
            activeLayoutID: activeLayout.id,
            activeLayoutPreset: preferences.activeLayoutPreset,
            destination: destination,
            showColumnBrowser: showColumnBrowser,
            showInspector: showInspector,
            rightPanel: rightPanel,
            selectedTrackIDs: selectedTrackIDs
        )
        isInNowPlayingMode = true
        preferences.activeLayoutPreset = .focus
        showColumnBrowser = false
        let npLayout = savedLayouts.first(where: { $0.id == WorkspaceLayout.nowPlayingID })
            ?? WorkspaceLayout.canonicalBuiltIn(for: .nowPlaying)
        rightPanel = (npLayout.rightPanel == .artworkInspector) ? .queue : npLayout.rightPanel
    }

    public func exitNowPlaying() {
        if let snapshot = nowPlayingReturnSnapshot {
            nowPlayingReturnSnapshot = nil
            isInNowPlayingMode = false
            do {
                isRestoringSessionState = true
                defer { isRestoringSessionState = false }
                if let prior = savedLayouts.first(where: { $0.id == snapshot.activeLayoutID }) {
                    activeLayout = prior
                }
                preferences.activeLayoutID = (snapshot.activeLayoutID == WorkspaceLayout.nowPlayingID)
                    ? WorkspaceLayout.songsID
                    : snapshot.activeLayoutID
                preferences.activeLayoutPreset = (snapshot.activeLayoutPreset == .focus) ? .browser : snapshot.activeLayoutPreset
                destination = snapshot.destination
                showColumnBrowser = snapshot.showColumnBrowser
                rightPanel = snapshot.rightPanel
                selectedTrackIDs = snapshot.selectedTrackIDs
            }
            if !isSecondaryWindow {
                savePreferences()
                scheduleSessionViewStatePersistence()
            }
            return
        }
        if isInNowPlaying {
            isInNowPlayingMode = false
            applyBuiltInLayout(.songs, persist: !isSecondaryWindow, recordUndo: false)
        }
    }

    public func applyLayoutPreset(_ preset: SKLayoutPreset) {
        if preset == .focus {
            enterNowPlaying()
            return
        }
        applyBuiltInLayout(BuiltInLayoutKind(legacyPreset: preset), persist: true, recordUndo: true)
    }

    public func increaseTextSize() {
        let next = preferences.textSize.nextLarger
        guard next != preferences.textSize else { return }
        setTextSize(next)
    }

    public func decreaseTextSize() {
        let next = preferences.textSize.nextSmaller
        guard next != preferences.textSize else { return }
        setTextSize(next)
    }

    public func openSpectrogram(for track: Track? = nil) {
        guard let target = track ?? selectedTracks.first ?? currentTrack else { return }
        activeSheet = .spectrogram(target)
    }

    public func startRadio(from track: Track? = nil) {
        if let seed = track ?? selectedTracks.first ?? currentTrack {
            activeRadioSeedTrack = seed
            // The page opens on the part that was shown last, for example the internet stations.
            radioWorkspaceMode = .seed
        }
        navigate(to: .radio)
    }

    public var hasBookletForCurrentSelection: Bool {
        _ = bookletAvailabilityRevision
        guard let target = selectedTracks.first ?? currentTrack,
              !target.filePath.isEmpty else { return false }
        let dirURL = URL(fileURLWithPath: target.filePath).deletingLastPathComponent().standardizedFileURL
        let key = dirURL.path
        if let cached = bookletAvailabilityCache[key] {
            return cached
        }
        scheduleBookletAvailabilityProbe(for: dirURL, cacheKey: key)
        return false
    }

    private func scheduleBookletAvailabilityProbe(for dirURL: URL, cacheKey: String) {
        guard !bookletProbeInFlightPaths.contains(cacheKey) else { return }
        bookletProbeInFlightPaths.insert(cacheKey)
        Task.detached(priority: .utility) { [weak self] in
            // The menu asks this for every song that is clicked, also on a drive that does not answer.
            let found = await FileReading.run { DigitalBookletItemLoader.hasBookletContent(in: dirURL) }
            await MainActor.run { [weak self] in
                guard let self else { return }
                self.bookletProbeInFlightPaths.remove(cacheKey)
                let previous = self.bookletAvailabilityCache[cacheKey] ?? false
                if self.bookletAvailabilityCache[cacheKey] == nil {
                    self.bookletAvailabilityOrder.append(cacheKey)
                    if self.bookletAvailabilityOrder.count > Self.maxBookletAvailabilityCacheEntries {
                        let evicted = self.bookletAvailabilityOrder.removeFirst()
                        self.bookletAvailabilityCache.removeValue(forKey: evicted)
                    }
                }
                self.bookletAvailabilityCache[cacheKey] = found
                if found && !previous {
                    self.bookletAvailabilityRevision &+= 1
                }
            }
        }
    }

    public func openBooklet(for track: Track? = nil) {
        guard let target = track ?? selectedTracks.first ?? currentTrack,
              !target.filePath.isEmpty else {
            showToast(String(localized: "No Booklet"), detail: String(localized: "Select a track first."))
            return
        }
        let dirURL = URL(fileURLWithPath: target.filePath).deletingLastPathComponent()
        Task { @MainActor [weak self] in
            // The folder can be on a slow network drive.
            let found = await Task.detached(priority: .userInitiated) {
                await FileReading.run { DigitalBookletItemLoader.hasBookletContent(in: dirURL) }
            }.value
            guard let self else { return }
            guard found else {
                self.showToast(String(localized: "No Booklet"), detail: String(localized: "No booklet was found in this album's folder."))
                return
            }
            _ = DigitalBookletWindowController.open(for: target, appState: self)
        }
    }

    /// P0-6 & P1-12: Persists a computed spectral integrity verdict & cutoff to SQLite and updates in-memory state.
    public func recordSpectralAnalysisResult(
        trackID: UUID,
        verdict: SpectralVerdict,
        effectiveCutoffHz: Double
    ) async {
        if let primary = primaryState {
            await primary.recordSpectralAnalysisResult(trackID: trackID, verdict: verdict, effectiveCutoffHz: effectiveCutoffHz)
            return
        }
        try? await database.updateSpectralAnalysis(
            trackID: trackID,
            verdict: verdict.rawValue,
            effectiveCutoffHz: effectiveCutoffHz
        )
        if var local = tracksByID[trackID] {
            local.spectralVerdict = verdict.rawValue
            local.effectiveCutoffHz = effectiveCutoffHz
            tracksByID[trackID] = local
            if currentTrack?.id == trackID {
                currentTrack = local
            }
            if let idx = allTracks.firstIndex(where: { $0.id == trackID }) {
                allTracks[idx] = local
            }
            libraryDataRevision &+= 1
            recomputeDisplayedTracks()
        }
    }

    public func cancelLibraryIntegrityScan() {
        if let primary = primaryState { return primary.cancelLibraryIntegrityScan() }
        integrityScanTask?.cancel()
    }

    /// P0-6, P1-12 & §12.8: Scans unscanned tracks for spectral integrity in a cancellable background task,
    /// persisting verdicts to SQLite and batching in-memory updates so 500k libraries stay O(n).
    public func scanLibraryIntegrity(tracks targetTracks: [Track]? = nil) async {
        if let primary = primaryState {
            await primary.scanLibraryIntegrity(tracks: targetTracks)
            return
        }
        if targetTracks == nil {
            // A large library may not have its tracks in memory yet.
            await ensureAllTracksHydratedIfNeeded()
        }
        // The run before this one ends first. Its end would take the status and Stop away from this one.
        while let running = integrityScanTask {
            running.cancel()
            await running.value
        }
        guard !isSwitchingLibrary else { return }
        let candidates = (targetTracks ?? allTracks).filter {
            !$0.isOffline && !$0.isCorrupt && ($0.spectralVerdict == nil || $0.spectralVerdict == SpectralVerdict.unscanned.rawValue)
        }
        guard !candidates.isEmpty else {
            showToast(String(localized: "Integrity Scan"), detail: String(localized: "All tracks already scanned"))
            return
        }
        isScanning = true
        let total = candidates.count
        scanStatusText = String(localized: "Integrity Scan")
        let work = runningWork.begin(String(localized: "Checking spectral integrity…"), total: total) { [weak self] in
            self?.cancelLibraryIntegrityScan()
        }

        let task = Task { [weak self] in
            guard let self else { return }
            defer {
                self.endAnalysisStatus()
                self.integrityScanTask = nil
                self.runningWork.end(work)
            }
            let analyzer = SpectralIntegrityAnalyzer()
            var scannedCount = 0
            var suspectCount = 0
            var pendingResults: [UUID: (track: Track, verdict: SpectralVerdict, cutoffHz: Double)] = [:]

            @MainActor
            func flushBatch() {
                guard !pendingResults.isEmpty else { return }
                self.updateTracksInMemory(pendingResults.values.map { $0.track }) { track in
                    guard let result = pendingResults[track.id] else { return }
                    track.spectralVerdict = result.verdict.rawValue
                    track.effectiveCutoffHz = result.cutoffHz
                }
                pendingResults.removeAll(keepingCapacity: true)
            }

            for track in candidates {
                if Task.isCancelled { break }
                if let res = try? await analyzer.analyze(track: track, renderSpectrogram: false) {
                    try? await self.database.updateSpectralAnalysis(
                        trackID: track.id,
                        verdict: res.verdict.rawValue,
                        effectiveCutoffHz: res.effectiveCutoffHz
                    )
                    pendingResults[track.id] = (track, res.verdict, res.effectiveCutoffHz)
                    if res.verdict.isSuspect { suspectCount += 1 }
                }
                scannedCount += 1
                work.set(done: scannedCount)
                if scannedCount % 25 == 0 || scannedCount == total {
                    flushBatch()
                }
            }
            flushBatch()
            if Task.isCancelled {
                self.showToast(String(localized: "Integrity Scan Cancelled"), detail: String(localized: "\(scannedCount) of \(total) checked"))
            } else {
                self.showToast(String(localized: "Integrity Scan Complete"), detail: String(localized: "\(scannedCount) checked · \(countText(suspectCount, "suspect file"))"))
            }
        }
        integrityScanTask = task
        await task.value
    }

    /// P1-16: AppState-owned background Sonic vector library analysis so leaving SonicRadioView never orphans or duplicates work.
    public func startSonicLibraryAnalysis() {
        if let primary = primaryState {
            primary.startSonicLibraryAnalysis()
            return
        }
        guard !isAnalyzingSonicLibrary else { return }
        let tracksToScan = allTracks.filter { !$0.isOffline && !$0.isCorrupt }
        guard !tracksToScan.isEmpty else { return }

        isAnalyzingSonicLibrary = true
        sonicAnalysisCompleted = 0
        sonicAnalysisTotal = tracksToScan.count
        isScanning = true
        scanStatusText = String(localized: "Sonic analysis in progress")
        let work = runningWork.begin(String(localized: "Analyzing how songs sound…"), total: tracksToScan.count) { [weak self] in
            self?.cancelSonicLibraryAnalysis()
        }

        let db = database
        let engine = SonicAnalysisEngine()
        sonicAnalysisTask?.cancel()
        sonicAnalysisTask = Task.detached(priority: .utility) { [weak self, runningWork] in
            defer { Task { @MainActor in runningWork.end(work) } }
            var done = 0
            var totalWithVectors = 0
            for track in tracksToScan {
                while !Task.isCancelled, ProcessInfo.processInfo.thermalState.rawValue >= ProcessInfo.ThermalState.serious.rawValue {
                    try? await Task.sleep(for: .seconds(2))
                }
                if Task.isCancelled { break }
                if let existing = try? await db.fetchSonicFeatures(trackID: track.id),
                   let vec = SonicFeatureVector(bytes: existing.vector),
                   vec.isNonZero {
                    totalWithVectors += 1
                } else if !LocalMapScan.needsDownload(track), let res = try? await engine.analyze(track: track), res.vector.isNonZero {
                    let record = SonicFeaturesRecord(
                        trackID: track.id,
                        vector: res.vector.toBytes(),
                        bpm: res.measuredBPM,
                        energy: Double(res.vector.values[22]),
                        brightness: Double(res.vector.values[12]),
                        analyzedAt: Date()
                    )
                    try? await db.upsertSonicFeatures(record)
                    totalWithVectors += 1
                }
                done += 1
                work.set(done: done)
                if done % 5 == 0 || done == tracksToScan.count {
                    let snapDone = done
                    let snapVecs = totalWithVectors
                    await MainActor.run { [weak self] in
                        self?.sonicAnalysisCompleted = snapDone
                        self?.sonicAnalyzedTrackCount = snapVecs
                    }
                }
            }
            let finalVecs = totalWithVectors
            // Stopped by the person or by a library switch: another analysis may be running by now.
            if Task.isCancelled { return }
            await MainActor.run { [weak self] in
                guard let self else { return }
                self.sonicAnalyzedTrackCount = finalVecs
                self.isAnalyzingSonicLibrary = false
                self.endAnalysisStatus()
                self.sonicAnalysisTask = nil
                self.showMeasuredToast(failed: tracksToScan.count - finalVecs, total: tracksToScan.count)
            }
        }
    }

    public func cancelSonicLibraryAnalysis() {
        if let primary = primaryState { return primary.cancelSonicLibraryAnalysis() }
        sonicAnalysisTask?.cancel()
        sonicAnalysisTask = nil
        isAnalyzingSonicLibrary = false
        endAnalysisStatus()
    }

    public func persistResumePositionIfNeeded(
        for track: Track,
        elapsedSeconds: Double,
        durationSeconds: Double
    ) async {
        guard let resume = rememberResumePosition(
            for: track,
            elapsedSeconds: elapsedSeconds,
            durationSeconds: durationSeconds
        ) else { return }
        try? await database.updateResumePosition(trackID: resume.trackID, seconds: resume.seconds)
    }

    /// Updates the resume position in memory and returns what to save, or nil when the track is too
    /// short for one. Kept apart from saving so playing the track again right away already sees it.
    func rememberResumePosition(
        for track: Track,
        elapsedSeconds: Double,
        durationSeconds: Double
    ) -> (trackID: UUID, seconds: Double?)? {
        let effectiveDuration = max(durationSeconds, track.effectiveDurationSeconds)
        guard ResumePlaybackHelper.shouldRememberPosition(
            durationSeconds: effectiveDuration,
            thresholdMinutes: preferences.resumeThresholdMinutes
        ) else {
            return nil
        }
        let valueToStore: Double?
        if elapsedSeconds < 5.0 || ResumePlaybackHelper.shouldClearPosition(elapsedSeconds: elapsedSeconds, durationSeconds: effectiveDuration) {
            valueToStore = nil
        } else {
            valueToStore = elapsedSeconds
        }
        updateInMemoryResumePosition(trackID: track.id, seconds: valueToStore)
        return (track.id, valueToStore)
    }

    public func clearResumePosition(for trackID: UUID) async {
        try? await database.updateResumePosition(trackID: trackID, seconds: nil)
        updateInMemoryResumePosition(trackID: trackID, seconds: nil)
    }

    func updateInMemoryResumePosition(trackID: UUID, seconds: Double?) {
        if tracksByID[trackID] != nil {
            placesInRecordings.removeValue(forKey: trackID)
        } else {
            let wasAlreadyTombstone = placesInRecordings[trackID].map { $0 == nil } ?? false
            placesInRecordings.updateValue(seconds, forKey: trackID)
            if seconds == nil && !wasAlreadyTombstone {
                placesInRecordingsClearedOrder.append(trackID)
            }
            if isVirtualizedLibraryMode, placesInRecordings.count > 2_048 {
                evictOldestClearedResumePositions(maxEntries: 2_048)
            }
        }
        if currentTrack?.id == trackID, currentTrack?.resumePositionSeconds != seconds {
            currentTrack?.resumePositionSeconds = seconds
        }
        if var local = tracksByID[trackID] {
            guard local.resumePositionSeconds != seconds else { return }
            local.resumePositionSeconds = seconds
            putIntoTracksByID([trackID: local])
            if let idx = allTracks.firstIndex(where: { $0.id == trackID }) {
                allTracks[idx] = local
            }
            if let idx = displayedTracks.firstIndex(where: { $0.id == trackID }) {
                displayedTracks[idx] = local
            }
            displayedTracksRevision &+= 1
        }
    }

    private func evictOldestClearedResumePositions(maxEntries: Int) {
        var cursor = 0
        while placesInRecordings.count > maxEntries && cursor < placesInRecordingsClearedOrder.count {
            let candidate = placesInRecordingsClearedOrder[cursor]
            cursor += 1
            if let stored = placesInRecordings[candidate], stored == nil {
                placesInRecordings.removeValue(forKey: candidate)
            }
        }
        if cursor > 0 {
            placesInRecordingsClearedOrder.removeFirst(cursor)
        }
        if placesInRecordings.count > maxEntries {
            for (id, value) in placesInRecordings where value == nil {
                placesInRecordings.removeValue(forKey: id)
                if placesInRecordings.count <= maxEntries { break }
            }
        }
    }

    /// Where the song of a row in a large library was left, also since its page was read.
    func placeInRecording(of row: TrackRowSummary) -> Double? {
        if let place = placesInRecordings[row.id] { return place }
        return row.resumePositionSeconds
    }

    public func restartCurrentTrack() async {
        guard let track = currentTrack else { return }
        await restartTrack(track)
    }

    public func restartTrack(_ track: Track) async {
        if let primary = primaryState {
            await primary.restartTrack(track)
            return
        }
        await clearResumePosition(for: track.id)
        if currentTrack?.id == track.id && playbackStatus != .stopped {
            cancelFadeOutAndStop(restoreVolume: true)
            try? await playbackEngine.seek(to: 0)
            lastObservedPlaybackTime = 0
            updateExternalNowPlaying()
            showToast(String(localized: "Restarted Track"), detail: track.displayTitle)
        } else if queueManager.playingIndex != nil, queueManager.currentTrackID == track.id {
            // Stopped in this song: only the song starts again, the queue stays.
            await startPlaybackOfCurrentQueueTrack(ignoreSavedResume: true)
        } else {
            if activeAlbumSessionTracker != nil {
                endAlbumSessionOnInterrupt()
            }
            invalidateContinuousAutoDJ(clearSelectedSource: true)
            autoDJPreviewTask?.cancel()
            let previousQueue = queueManager.snapshot()
            let previousTime = currentTimeSeconds
            let wasPlaying = playbackStatus == .playing
            queueManager.replaceQueue([track.id], startAt: 0, tracksByID: tracksByID)
            recordQueueReplacementUndoIfNeeded(previous: previousQueue, previousTime: previousTime, wasPlaying: wasPlaying)
            syncQueueSnapshot()
            await startPlaybackOfCurrentQueueTrack(ignoreSavedResume: true)
        }
    }

    var pairedDevicesFileURL: URL {
        appDataDirectory.appendingPathComponent("paired-devices.json")
    }

    func loadPersistedPairedDevices() {
        if let data = try? Data(contentsOf: pairedDevicesFileURL),
           let decoded = try? JSONDecoder().decode([PairedDeviceDescriptor].self, from: data) {
            self.pairedDevices = decoded
        }
    }

    public func updatePairedDevices(_ devices: [PairedDeviceDescriptor]) {
        self.pairedDevices = devices
        if let primary = primaryState {
            primary.updatePairedDevices(devices)
            return
        }
        if let data = try? JSONEncoder().encode(devices) {
            try? data.write(to: pairedDevicesFileURL, options: .atomic)
        }
    }

    // MARK: - SonoKeepAppCommandDelegate (Shortcuts, AppleScript, URL Scheme, Hotkeys)
    // The radio answers first, as it does for the Mac's own media keys.
    public func handlePlayPause() async { answerPress(.toggle) }
    public func handlePlay() async {
        if internetRadioPlayer.answer(.play) { return }
        if playbackEngine.status == .paused || playbackEngine.status == .loading {
            cancelFadeOutAndStop(restoreVolume: false)
            playbackEngine.resume()
        } else if playbackStatus == .stopped {
            if !selectionChangedSinceStop, continueStoppedQueue() { return }
            if let first = selectedTracks.first ?? displayedTracks.first(where: { !$0.isOffline }) ?? allTracks.first(where: { !$0.isOffline }) {
                await playTrack(first)
            } else {
                // The list of a large library is not in memory; the button in the window knows where to look.
                togglePlayPause()
            }
        }
    }
    public func handlePause() async {
        if internetRadioPlayer.answer(.pause) { return }
        cancelFadeOutAndStop(restoreVolume: false)
        playbackEngine.pause()
    }
    public func handleStop() async {
        if let primary = primaryState {
            await primary.handleStop()
            return
        }
        newPlayWish()
        if internetRadioPlayer.answer(.stop) { return }
        playbackCommandCount &+= 1
        stopNeedleDrop()
        cancelFadeOutAndStop(restoreVolume: true)
        stopEarMatchProbe()
        // Not waited for: the database can be busy for seconds during a scan, and a song started meanwhile would be stopped.
        let saving = currentTrack.map { saveListeningState(of: $0) }
        playbackEngine.stop()
        if activeAlbumSessionTracker != nil {
            _ = await endAlbumSession()
        }
        #if !MAC_APP_STORE
        if preferences.discordPresenceEnabled {
            await discordPresence.clearPresence()
        }
        #endif
        await saving?.value
    }
    /// A press on a remote control or a hotkey, answered at once.
    func answerPress(_ button: InternetRadioPlayer.SystemButton) {
        if button == .stop { newPlayWish() } // Also when it is the radio that ends.
        if internetRadioPlayer.answer(button) { return }
        switch button {
        // While a song is still opening, Play and Pause say how it starts. Play/Pause would turn that round.
        case .play:
            if playbackEngine.status == .loading { playbackEngine.resume() } else if playbackStatus != .playing { togglePlayPause() }
        case .pause:
            if playbackEngine.status == .loading { playbackEngine.pause() } else if playbackStatus == .playing { togglePlayPause() }
        case .toggle: togglePlayPause()
        case .stop: stopPlayback()
        }
    }
    public func handleNextTrack() async { await nextTrack() }
    public func handlePreviousTrack() async { await previousTrack() }

    public func handlePlayTrack(id: UUID) async -> Bool {
        guard let track = await resolveFullTrack(id: id) else { return false }
        await playTrack(track)
        return true
    }

    public func handleOpenPlaylist(id: UUID) async -> Bool {
        if manualPlaylists.contains(where: { $0.id == id }) {
            navigate(to: .manualPlaylist(id))
            return true
        }
        if smartPlaylists.contains(where: { $0.id == id }) {
            navigate(to: .smartPlaylist(id))
            return true
        }
        return false
    }

    public func handlePlayPlaylist(named name: String) async -> Bool {
        // Exact name first. A spoken name comes without the right capitals and accents.
        let wanted = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let matches: [(String) -> Bool] = [
            { $0 == wanted },
            { $0.compare(wanted, options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive]) == .orderedSame }
        ]
        for isMatch in matches {
            if let playlist = manualPlaylists.first(where: { isMatch($0.name) }) {
                await playTracks(await songsUnlessStopped { await resolveFullTracks(ids: playlist.trackIDs) })
                return true
            }
            if let playlist = smartPlaylists.first(where: { isMatch($0.name) }) {
                await playTracks(await songsUnlessStopped { await smartPlaylistTracks(playlist) })
                return true
            }
        }
        return false
    }

    public func handleOpenAlbum(artist: String?, album: String) async {
        func quoted(_ name: String) -> String {
            let plain = name.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
            return "\"\(plain)\""
        }
        navigate(to: .allTracks)
        if let artist, !artist.isEmpty {
            searchQuery = "artist:\(quoted(artist)) album:\(quoted(album))"
        } else {
            searchQuery = "album:\(quoted(album))"
        }
    }

    public func handleSearch(query: String) async -> [SearchResultSummary] {
        destination = .allTracks
        searchQuery = query
        searchDebounceTask?.cancel()
        recomputeDisplayedTracks()
        if let pending = filterTask {
            await pending.value
        }
        return displayedTracks.prefix(50).map {
            SearchResultSummary(id: $0.id, title: $0.displayTitle, artist: $0.artistDisplay, album: $0.album)
        }
    }

    public func handleRateTrack(id: UUID?, rating: Int) async -> Bool {
        if let primary = primaryState {
            return await primary.handleRateTrack(id: id, rating: rating)
        }
        guard !isSwitchingLibrary else { return false }
        guard let targetID = id ?? currentTrack?.id else { return false }
        guard scratchTracksByID[targetID] == nil else { return false }
        let expectedGen = activeLibraryGeneration
        let expectedDBID = ObjectIdentifier(database)
        guard await resolveFullTrack(id: targetID) != nil,
              !isSwitchingLibrary,
              activeLibraryGeneration == expectedGen,
              ObjectIdentifier(database) == expectedDBID else {
            return false
        }
        await setTrackRating(trackID: targetID, rating: rating)
        return true
    }

    public func handleSetTrackLoved(id: UUID?, isLoved: Bool) async -> Bool {
        if let primary = primaryState {
            return await primary.handleSetTrackLoved(id: id, isLoved: isLoved)
        }
        guard !isSwitchingLibrary else { return false }
        guard let targetID = id ?? currentTrack?.id else { return false }
        guard scratchTracksByID[targetID] == nil else { return false }
        let expectedGen = activeLibraryGeneration
        let expectedDBID = ObjectIdentifier(database)
        guard await resolveFullTrack(id: targetID) != nil,
              !isSwitchingLibrary,
              activeLibraryGeneration == expectedGen,
              ObjectIdentifier(database) == expectedDBID else {
            return false
        }
        await setTrackLoved(trackID: targetID, isLoved: isLoved)
        return true
    }

    public func handleToggleLoveCurrentTrack() async -> Bool {
        if let primary = primaryState {
            return await primary.handleToggleLoveCurrentTrack()
        }
        guard !isSwitchingLibrary, let track = currentTrack else { return false }
        guard scratchTracksByID[track.id] == nil else { return false }
        await setTrackLoved(trackID: track.id, isLoved: !track.isLoved)
        return true
    }

    public func handleToggleMiniPlayer() async {
        if let primary = primaryState {
            await primary.handleToggleMiniPlayer()
            return
        }
        onToggleMiniPlayerRequested?()
    }

    public func handleOpenCommandPalette() async {
        isCommandPalettePresented = true
    }

    public func handleStartRadio() async {
        startRadio()
    }

    public func handleOpenInbox() async {
        navigate(to: .inbox)
    }

    public func handleShowYearInReview() async {
        navigate(to: .insights(.yearInReview))
    }

    public func currentNowPlayingSnapshot() async -> NowPlayingSnapshot {
        makeCurrentNowPlayingSnapshot()
    }
}

// MARK: - Resume Playback Pure Helpers (Opus Spec §9.7)

public enum ResumePlaybackHelper {
    public static let completionClearRatio: Double = 0.95
    public static let minimumSaveElapsedSeconds: Double = 5.0

    public static func shouldRememberPosition(durationSeconds: Double, thresholdMinutes: Int) -> Bool {
        guard thresholdMinutes > 0 else { return false }
        return durationSeconds >= Double(thresholdMinutes) * 60.0
    }

    public static func shouldClearPosition(elapsedSeconds: Double, durationSeconds: Double) -> Bool {
        guard durationSeconds > 0 else { return true }
        return (elapsedSeconds / durationSeconds) >= completionClearRatio
    }

    public static func shouldResume(
        durationSeconds: Double,
        resumePositionSeconds: Double?,
        thresholdMinutes: Int
    ) -> Bool {
        guard let pos = resumePositionSeconds, pos >= minimumSaveElapsedSeconds else { return false }
        guard shouldRememberPosition(durationSeconds: durationSeconds, thresholdMinutes: thresholdMinutes) else { return false }
        return !shouldClearPosition(elapsedSeconds: pos, durationSeconds: durationSeconds)
    }

    public static func formattedRemainingBadge(
        durationSeconds: Double,
        resumePositionSeconds: Double?,
        thresholdMinutes: Int = 15
    ) -> String? {
        guard shouldResume(
            durationSeconds: durationSeconds,
            resumePositionSeconds: resumePositionSeconds,
            thresholdMinutes: thresholdMinutes
        ), let pos = resumePositionSeconds else {
            return nil
        }
        let remaining = max(1, Int(clamped: (durationSeconds - pos).rounded()))
        return String(localized: "◔ \(formattedTimestamp(Double(remaining))) left")
    }

    public static func formattedTimestamp(_ seconds: Double) -> String {
        let total = max(0, Int(clamped: seconds.rounded()))
        let hours = total / 3600
        let mins = (total % 3600) / 60
        let secs = total % 60
        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, mins, secs)
        }
        return String(format: "%d:%02d", mins, secs)
    }
}

import AppKit
import Foundation
import SonoKeepAudio
import SonoKeepCore
import SonoKeepMetadata

// MARK: - Wave L1 Edition Compare State

public struct WaveLEditionCompareState: Equatable, Sendable {
    public var trackA: Track?
    public var trackB: Track?
    public var fingerprintA: MasterFingerprint?
    public var fingerprintB: MasterFingerprint?
    public var waveformA: WaveformEnvelope?
    public var waveformB: WaveformEnvelope?
    public var alignment: EditionAlignmentResult?
    public var diff: EditionDiff?
    public var activePosition: EditionRockerPosition
    public var manualNudgeSeconds: Double
    public var isAnalyzing: Bool
    public var isSwitching: Bool
    public var isAuditioning: Bool
    public var errorMessage: String?
    public var physicalLabelA: String?
    public var physicalLabelB: String?

    public init(
        trackA: Track? = nil,
        trackB: Track? = nil,
        fingerprintA: MasterFingerprint? = nil,
        fingerprintB: MasterFingerprint? = nil,
        waveformA: WaveformEnvelope? = nil,
        waveformB: WaveformEnvelope? = nil,
        alignment: EditionAlignmentResult? = nil,
        diff: EditionDiff? = nil,
        activePosition: EditionRockerPosition = .a,
        manualNudgeSeconds: Double = 0.0,
        isAnalyzing: Bool = false,
        isSwitching: Bool = false,
        isAuditioning: Bool = false,
        errorMessage: String? = nil,
        physicalLabelA: String? = nil,
        physicalLabelB: String? = nil
    ) {
        self.trackA = trackA
        self.trackB = trackB
        self.fingerprintA = fingerprintA
        self.fingerprintB = fingerprintB
        self.waveformA = waveformA
        self.waveformB = waveformB
        self.alignment = alignment
        self.diff = diff
        self.activePosition = activePosition
        self.manualNudgeSeconds = manualNudgeSeconds
        self.isAnalyzing = isAnalyzing
        self.isSwitching = isSwitching
        self.isAuditioning = isAuditioning
        self.errorMessage = errorMessage
        self.physicalLabelA = physicalLabelA
        self.physicalLabelB = physicalLabelB
    }

    /// Alignment adjusted by any manual ±10 ms user nudge when automatic alignment was uncertain.
    public var effectiveAlignment: EditionAlignmentResult? {
        guard let alignment else {
            guard abs(manualNudgeSeconds) > 1e-6 else { return nil }
            return EditionAlignmentResult(
                offsetSeconds: manualNudgeSeconds,
                speedDriftPPM: 0,
                confidence: 0,
                isReliable: false
            )
        }
        guard abs(manualNudgeSeconds) > 1e-6 else { return alignment }
        return EditionAlignmentResult(
            offsetSeconds: alignment.offsetSeconds + manualNudgeSeconds,
            speedDriftPPM: alignment.speedDriftPPM,
            confidence: alignment.confidence,
            isReliable: alignment.isReliable
        )
    }

    public var isReady: Bool {
        fingerprintA != nil && fingerprintB != nil && diff != nil
    }
}

/// Key and tempo chosen between a measurement and the file's own tags.
struct EffectiveHarmonics: Sendable, Equatable {
    var key: HarmonicKey?
    var keyConfidence: Double
    var isKeyFromTag: Bool
    var bpm: Double?
    var bpmConfidence: Double
}

// MARK: - Wave L State & Workflows (L1–L4, All Functional Features 100% Free)

@MainActor
public extension AppState {

    /// Convenience read-only alias matching Studio Pass entitlement state.
    var isStudioPassUnlocked: Bool {
        hasStudioPassEntitlement
    }

    // MARK: - Cross-Library Isolation

    /// Returns `true` only when the active library generation and database instance still match
    /// the generation and database captured before an async Wave L operation began.
    internal func isWaveLLibraryCurrent(expectedGeneration: UInt64, expectedDBID: ObjectIdentifier) -> Bool {
        waveLLibraryGeneration == expectedGeneration && ObjectIdentifier(self.database) == expectedDBID
    }

    /// Cancels all in-flight Wave L background tasks, bumps `waveLLibraryGeneration`, stops any active
    /// Edition Compare audition, restores any locked Album Session settings, and clears all library-scoped
    /// Wave L caches so outgoing library data can never leak into a newly switched destination library.
    func resetWaveLStateForLibrarySwitch() {
        waveLLibraryGeneration &+= 1

        masteringAtlasRunToken &+= 1
        masteringAtlasMeasureTask?.cancel()
        masteringAtlasMeasureTask = nil
        isMeasuringMasteringAtlas = false
        masteringAtlasMeasureProgress = nil

        harmonicAnalysisTask?.cancel()
        harmonicAnalysisTask = nil
        isAnalyzingHarmonicLibrary = false
        harmonicAnalysisProgress = nil

        editionCompareAnalysisToken &+= 1
        editionCompareAuditionToken &+= 1
        editionCompareTask?.cancel()
        editionCompareTask = nil

        harmonicFlowPlanTask?.cancel()
        harmonicFlowPlanTask = nil

        if !isSecondaryWindow {
            stopEditionCompareAudition()
            if isEditionComparePresented {
                isEditionComparePresented = false
                EditionCompareWindowController.shared.close()
            }
            if (liveAlbumSessionTracker ?? activeAlbumSessionTracker) != nil {
                _ = finalizeAndRestoreActiveAlbumSession()
            }
        } else {
            isEditionComparePresented = false
            liveAlbumSessionTracker = nil
            activeAlbumSessionTracker = nil
            activeAlbumSessionPauseAtSideBreak = false
            playbackProgress.albumSessionSideRemainingSeconds = nil
        }

        editionCompareState = WaveLEditionCompareState()
        pendingABXSessionConfig = nil
        masteringAtlasSummary = .empty
        harmonicAnalysesByTrackID = [:]
        sonicEnergyByTrackID = [:]
        heardInFullSessions = []
        physicalEditions = []
        physicalEditionLinksByEditionID = [:]
        isDiscogsImportSheetPresented = false
        clearQueueUndoHistory()
    }

    // MARK: - L1: Edition Compare & Mastering Atlas

    /// Opens the Master Diff surface for `trackA` and `trackB` (auto-selecting the top local candidate if `trackB` is nil).
    func openEditionCompare(trackA: Track, trackB: Track? = nil) {
        if let primary = primaryState {
            primary.openEditionCompare(trackA: trackA, trackB: trackB)
            return
        }
        if blockedByBlindTest() { return }
        stopEditionCompareAudition()
        let resolvedB = trackB
        editionCompareState = WaveLEditionCompareState(
            trackA: trackA,
            trackB: resolvedB,
            activePosition: .a,
            manualNudgeSeconds: 0.0,
            isAnalyzing: resolvedB != nil,
            isSwitching: false,
            isAuditioning: false,
            errorMessage: resolvedB == nil ? String(localized: "Select a second edition to compare.") : nil,
            physicalLabelA: physicalCatalogueLabel(for: trackA),
            physicalLabelB: resolvedB.flatMap { physicalCatalogueLabel(for: $0) }
        )
        isEditionComparePresented = true
        EditionCompareWindowController.shared.present(appState: self)

        if let resolvedB {
            startEditionCompareAnalysis(trackA: trackA, trackB: resolvedB)
            return
        }
        Task { [weak self] in
            guard let found = await self?.editionCandidates(for: trackA).first?.track,
                  let self, self.isEditionComparePresented,
                  self.editionCompareState.trackA?.id == trackA.id, self.editionCompareState.trackB == nil else { return }
            self.openEditionCompare(trackA: trackA, trackB: found)
        }
    }

    /// Cancels any prior Edition Compare analysis and schedules a fresh race-guarded analysis task.
    func startEditionCompareAnalysis(trackA: Track, trackB: Track) {
        if let primary = primaryState {
            primary.startEditionCompareAnalysis(trackA: trackA, trackB: trackB)
            return
        }
        let expectedGeneration = waveLLibraryGeneration
        let expectedDBID = ObjectIdentifier(database)
        editionCompareTask?.cancel()
        editionCompareAnalysisToken &+= 1
        let scheduledToken = editionCompareAnalysisToken
        editionCompareTask = Task { @MainActor [weak self] in
            guard let self,
                  !Task.isCancelled,
                  self.editionCompareAnalysisToken == scheduledToken,
                  self.isWaveLLibraryCurrent(expectedGeneration: expectedGeneration, expectedDBID: expectedDBID) else {
                return
            }
            await self.analyzeEditionPair(trackA: trackA, trackB: trackB)
        }
    }

    /// Stops a running analysis when the window closes, because nothing would show its result.
    func cancelEditionCompareAnalysis() {
        if let primary = primaryState {
            primary.cancelEditionCompareAnalysis()
            return
        }
        editionCompareAnalysisToken &+= 1
        editionCompareTask?.cancel()
        editionCompareTask = nil
        editionCompareState.isAnalyzing = false
    }

    /// Finds other editions of `track` in the library, the surest first.
    func editionCandidates(for track: Track) async -> [EditionCandidate] {
        if let primary = primaryState {
            return await primary.editionCandidates(for: track)
        }
        var library = allTracks
        if library.isEmpty {
            // A large library is not in memory. Other editions carry the title too; only words, so that nothing in it counts as a search command.
            let words = EditionTitleNormalizer.strippedTitle(track.title).lowercased()
                .split { !$0.isLetter && !$0.isNumber }.joined(separator: " ")
            guard !words.isEmpty else { return [] }
            library = (try? await database.searchTracks(query: words, limit: 500)) ?? []
        }
        let pool = library
        return await Task.detached(priority: .userInitiated) {
            EditionMatcher.findCandidates(for: track, in: pool) { reference, candidate in
                guard let fpA = reference.audioFingerprint, !fpA.isEmpty,
                      let fpB = candidate.audioFingerprint, !fpB.isEmpty else {
                    return nil
                }
                return AudioFingerprinter.similarity(between: fpA, and: fpB)
            }
        }.value
    }

    /// Streams both editions through `MasterFingerprintAnalyzer` + `MasterFingerprintCache`, aligns their
    /// 100 Hz envelopes via `EditionAligner`, computes deterministic `EditionDiff`, and loads K1 spectral strips.
    func analyzeEditionPair(trackA: Track, trackB: Track) async {
        if let primary = primaryState {
            await primary.analyzeEditionPair(trackA: trackA, trackB: trackB)
            return
        }

        let expectedGeneration = waveLLibraryGeneration
        let targetDB = database
        let expectedDBID = ObjectIdentifier(targetDB)
        guard isWaveLLibraryCurrent(expectedGeneration: expectedGeneration, expectedDBID: expectedDBID) else {
            return
        }
        editionCompareAnalysisToken &+= 1
        let analysisToken = editionCompareAnalysisToken

        if editionCompareState.isAuditioning,
           editionCompareState.trackA?.id != trackA.id || editionCompareState.trackB?.id != trackB.id {
            stopEditionCompareAudition()
        }

        let labelA = await resolvePhysicalCatalogueLabel(
            for: trackA,
            expectedGeneration: expectedGeneration,
            targetDB: targetDB,
            expectedDBID: expectedDBID
        )
        guard !Task.isCancelled,
              editionCompareAnalysisToken == analysisToken,
              isWaveLLibraryCurrent(expectedGeneration: expectedGeneration, expectedDBID: expectedDBID) else {
            return
        }
        let labelB = await resolvePhysicalCatalogueLabel(
            for: trackB,
            expectedGeneration: expectedGeneration,
            targetDB: targetDB,
            expectedDBID: expectedDBID
        )
        guard !Task.isCancelled,
              editionCompareAnalysisToken == analysisToken,
              isWaveLLibraryCurrent(expectedGeneration: expectedGeneration, expectedDBID: expectedDBID) else {
            return
        }

        editionCompareState.trackA = trackA
        editionCompareState.trackB = trackB
        editionCompareState.physicalLabelA = labelA
        editionCompareState.physicalLabelB = labelB
        editionCompareState.fingerprintA = nil
        editionCompareState.fingerprintB = nil
        editionCompareState.waveformA = nil
        editionCompareState.waveformB = nil
        editionCompareState.alignment = nil
        editionCompareState.diff = nil
        editionCompareState.manualNudgeSeconds = 0.0
        editionCompareState.isAnalyzing = true
        editionCompareState.errorMessage = nil

        let cache = masterFingerprintCache
        let wfCache = editionCompareWaveformCache
        let analyzer = MasterFingerprintAnalyzer()
        let wfAnalyzer = WaveformAnalyzer()

        do {
            async let fpATask = analyzer.analyze(track: trackA, cache: cache)
            async let fpBTask = analyzer.analyze(track: trackB, cache: cache)
            async let wfATask = Self.loadEditionWaveformBestEffort(for: trackA, analyzer: wfAnalyzer, cache: wfCache)
            async let wfBTask = Self.loadEditionWaveformBestEffort(for: trackB, analyzer: wfAnalyzer, cache: wfCache)

            let fpA = try await fpATask
            let fpB = try await fpBTask
            let wfA = await wfATask
            let wfB = await wfBTask
            try Task.checkCancellation()
            guard editionCompareAnalysisToken == analysisToken,
                  isWaveLLibraryCurrent(expectedGeneration: expectedGeneration, expectedDBID: expectedDBID) else {
                return
            }

            let alignment = EditionAligner.align(fingerprintA: fpA, fingerprintB: fpB)
            let diff = EditionDiff.compute(editionA: fpA, editionB: fpB, alignment: alignment)

            guard editionCompareAnalysisToken == analysisToken,
                  editionCompareState.trackA?.id == trackA.id,
                  editionCompareState.trackB?.id == trackB.id else {
                return
            }

            editionCompareState.fingerprintA = fpA
            editionCompareState.fingerprintB = fpB
            editionCompareState.waveformA = wfA
            editionCompareState.waveformB = wfB
            editionCompareState.alignment = alignment
            editionCompareState.diff = diff
            editionCompareState.isAnalyzing = false
            editionCompareState.errorMessage = nil
        } catch is CancellationError {
            if editionCompareAnalysisToken == analysisToken,
               isWaveLLibraryCurrent(expectedGeneration: expectedGeneration, expectedDBID: expectedDBID) {
                editionCompareState.isAnalyzing = false
            }
        } catch {
            if editionCompareAnalysisToken == analysisToken,
               isWaveLLibraryCurrent(expectedGeneration: expectedGeneration, expectedDBID: expectedDBID) {
                editionCompareState.isAnalyzing = false
                editionCompareState.errorMessage = error.plainText
            }
        }
    }

    /// Auditions edition A or B using the private ABX audition path with measured `diff.loudnessMatchGainDbForB`
    /// and aligned timestamp mapping `t_B = t_A + offset + drift · t_A`. Sets honest `isSwitching` during decoder reopen.
    func auditionEditionCompare(_ position: EditionRockerPosition, atPositionASeconds explicitPositionA: Double? = nil) async {
        if let primary = primaryState {
            await primary.auditionEditionCompare(position, atPositionASeconds: explicitPositionA)
            return
        }
        guard let trackA = editionCompareState.trackA,
              let trackB = editionCompareState.trackB else {
            return
        }

        let expectedGeneration = waveLLibraryGeneration
        let targetDB = database
        let expectedDBID = ObjectIdentifier(targetDB)
        guard isWaveLLibraryCurrent(expectedGeneration: expectedGeneration, expectedDBID: expectedDBID) else {
            return
        }
        editionCompareAuditionToken &+= 1
        let auditionToken = editionCompareAuditionToken

        let previousPosition = editionCompareState.activePosition
        let effAlignment = editionCompareState.effectiveAlignment

        let positionA: Double
        if let explicitPositionA, explicitPositionA.isFinite {
            positionA = max(0, explicitPositionA)
        } else if editionCompareState.isAuditioning || currentTrack?.id == trackA.id || currentTrack?.id == trackB.id {
            let liveTime = max(0, playbackEngine.currentTimeSeconds)
            if previousPosition == .b, let effAlignment {
                positionA = max(0, effAlignment.mappedPositionInA(fromB: liveTime))
            } else {
                positionA = liveTime
            }
        } else {
            positionA = 0.0
        }

        editionCompareState.activePosition = position
        editionCompareState.isSwitching = true
        editionCompareState.isAuditioning = true
        defer {
            if editionCompareAuditionToken == auditionToken,
               isWaveLLibraryCurrent(expectedGeneration: expectedGeneration, expectedDBID: expectedDBID) {
                editionCompareState.isSwitching = false
            }
        }

        let levelMatch = LevelMatch(gainForB: editionCompareState.diff?.loudnessMatchGainDbForB ?? 0.0)
        switch position {
        case .a:
            let clampedA = trackA.effectiveDurationSeconds > 0
                ? min(max(0, positionA), max(0, trackA.effectiveDurationSeconds - 0.5))
                : max(0, positionA)
            await auditionABXTrack(trackA, startAt: clampedA, gainTrimDb: levelMatch.trimADb)
        case .b:
            let mappedB = effAlignment?.mappedPositionInB(fromA: positionA) ?? positionA
            let clampedB = trackB.effectiveDurationSeconds > 0
                ? min(max(0, mappedB), max(0, trackB.effectiveDurationSeconds - 0.5))
                : max(0, mappedB)
            await auditionABXTrack(trackB, startAt: clampedB, gainTrimDb: levelMatch.trimBDb)
        }

        if editionCompareAuditionToken != auditionToken {
            if !editionCompareState.isAuditioning {
                endABXBlindSession()
            }
            return
        }
        if !isWaveLLibraryCurrent(expectedGeneration: expectedGeneration, expectedDBID: expectedDBID)
            || !editionCompareState.isAuditioning {
            endABXBlindSession()
            return
        }
        editionCompareState.isAuditioning = isABXBlindSessionActive || playbackEngine.isPrivateABXAuditionActive
    }

    /// Cleanly stops any active Edition Compare private audition, resets loudness-match gain trim
    /// and private ABX isolation flags, and clears `editionCompareState.isAuditioning`.
    func stopEditionCompareAudition() {
        if let primary = primaryState {
            primary.stopEditionCompareAudition()
            return
        }
        editionCompareAuditionToken &+= 1
        let wasPrivateEngineAudition = playbackEngine.isPrivateABXAuditionActive
        let wasAuditioning = editionCompareState.isAuditioning
            || isABXBlindSessionActive
            || wasPrivateEngineAudition
        editionCompareState.isAuditioning = false
        editionCompareState.isSwitching = false
        if wasAuditioning {
            endABXBlindSession()
        }
    }

    /// Applies a manual ±10 ms (or custom) alignment nudge when automatic alignment confidence is uncertain.
    func nudgeEditionCompareAlignment(by deltaSeconds: Double) {
        if let primary = primaryState {
            primary.nudgeEditionCompareAlignment(by: deltaSeconds)
            return
        }
        let next = min(10.0, max(-10.0, editionCompareState.manualNudgeSeconds + deltaSeconds))
        editionCompareState.manualNudgeSeconds = (next * 1000.0).rounded() / 1000.0
        if let fpA = editionCompareState.fingerprintA,
           let fpB = editionCompareState.fingerprintB {
            editionCompareState.diff = EditionDiff.compute(
                editionA: fpA,
                editionB: fpB,
                alignment: editionCompareState.effectiveAlignment
            )
        }
    }

    /// Populates `pendingABXSessionConfig` with measured loudness override and alignment offset/drift,
    /// then navigates straight to the Double-Blind ABX Comparator tab.
    func openABXForEditionCompare() {
        if let primary = primaryState {
            primary.openABXForEditionCompare()
            return
        }
        guard let trackA = editionCompareState.trackA,
              let trackB = editionCompareState.trackB else {
            return
        }
        let effAlignment = editionCompareState.effectiveAlignment
        let config = ABXSessionConfig(
            trackA: trackA,
            trackB: trackB,
            trialCount: 16,
            loudnessMatchEnabled: true,
            loudnessMatchOverrideDb: editionCompareState.diff?.loudnessMatchGainDbForB,
            alignmentOffsetSeconds: effAlignment?.offsetSeconds ?? 0.0,
            alignmentDriftPPM: effAlignment?.speedDriftPPM ?? 0.0
        )
        pendingABXSessionConfig = config
        stopEditionCompareAudition()
        isEditionComparePresented = false
        EditionCompareWindowController.shared.close()
        eqConsoleTab = .abxComparator
        destination = .eqAndDSP
    }

    /// Refreshes the SQL-aggregated Mastering Atlas summary.
    func refreshMasteringAtlas() async {
        if let primary = primaryState {
            await primary.refreshMasteringAtlas()
            return
        }
        let expectedGeneration = waveLLibraryGeneration
        let targetDB = database
        let expectedDBID = ObjectIdentifier(targetDB)
        guard isWaveLLibraryCurrent(expectedGeneration: expectedGeneration, expectedDBID: expectedDBID) else {
            return
        }
        if let summary = try? await targetDB.fetchMasteringAtlasSummary() {
            guard !Task.isCancelled,
                  isWaveLLibraryCurrent(expectedGeneration: expectedGeneration, expectedDBID: expectedDBID) else {
                return
            }
            masteringAtlasSummary = summary
        }
    }

    /// Background cancellable scan measuring missing DR/LUFS via `MasterFingerprintAnalyzer` (never modifies files on disk).
    func measureMissingMasteringAtlasTracks() {
        if let primary = primaryState {
            primary.measureMissingMasteringAtlasTracks()
            return
        }
        masteringAtlasRunToken &+= 1
        let runToken = masteringAtlasRunToken
        masteringAtlasMeasureTask?.cancel()
        let expectedGeneration = waveLLibraryGeneration
        let targetDB = database
        let expectedDBID = ObjectIdentifier(targetDB)

        let missing = allTracks.filter { !$0.isOffline && !$0.isCorrupt && ($0.dynamicRangeDR == nil || ($0.dynamicRangeDR ?? 0) <= 0) }
        guard !missing.isEmpty else {
            isMeasuringMasteringAtlas = false
            masteringAtlasMeasureProgress = nil
            Task { @MainActor [weak self] in
                guard let self,
                      self.masteringAtlasRunToken == runToken,
                      self.isWaveLLibraryCurrent(expectedGeneration: expectedGeneration, expectedDBID: expectedDBID) else {
                    return
                }
                await self.refreshMasteringAtlas()
            }
            return
        }

        isMeasuringMasteringAtlas = true
        masteringAtlasMeasureProgress = (0, missing.count)
        let work = runningWork.begin(String(localized: "Measuring dynamics…"), total: missing.count) { [weak self] in
            self?.cancelMasteringAtlasMeasurement()
        }
        let cache = masterFingerprintCache
        let analyzer = MasterFingerprintAnalyzer()

        masteringAtlasMeasureTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                self.runningWork.end(work)
                if self.masteringAtlasRunToken == runToken,
                   self.isWaveLLibraryCurrent(expectedGeneration: expectedGeneration, expectedDBID: expectedDBID) {
                    self.isMeasuringMasteringAtlas = false
                    self.masteringAtlasMeasureProgress = nil
                    self.masteringAtlasMeasureTask = nil
                }
            }
            var measured: [UUID: (dynamicRangeDR: Int, peakToLoudnessRatio: Double?)] = [:]
            var failedCount = 0
            for (idx, track) in missing.enumerated() {
                if Task.isCancelled
                    || self.masteringAtlasRunToken != runToken
                    || !self.isWaveLLibraryCurrent(expectedGeneration: expectedGeneration, expectedDBID: expectedDBID) {
                    break
                }
                let fp = try? await analyzer.analyze(track: track, cache: cache)
                guard !Task.isCancelled,
                      self.masteringAtlasRunToken == runToken,
                      self.isWaveLLibraryCurrent(expectedGeneration: expectedGeneration, expectedDBID: expectedDBID) else {
                    break
                }
                if let fp, fp.dynamicRangeDR > 0 {
                    // Leave ReplayGain alone: it would change how loud the track plays.
                    measured[track.id] = (max(1, Int(fp.dynamicRangeDR.rounded())), fp.peakToLoudnessRatioDB)
                } else {
                    failedCount += 1
                }
                self.masteringAtlasMeasureProgress = (idx + 1, missing.count)
                work.set(done: idx + 1)
                if measured.count >= 16 {
                    guard !Task.isCancelled,
                          self.masteringAtlasRunToken == runToken,
                          self.isWaveLLibraryCurrent(expectedGeneration: expectedGeneration, expectedDBID: expectedDBID) else {
                        break
                    }
                    try? await targetDB.updateDynamicRange(measured)
                    guard !Task.isCancelled,
                          self.masteringAtlasRunToken == runToken,
                          self.isWaveLLibraryCurrent(expectedGeneration: expectedGeneration, expectedDBID: expectedDBID) else {
                        break
                    }
                    self.applyMeasuredDynamicRange(measured)
                    measured.removeAll(keepingCapacity: true)
                    await self.refreshMasteringAtlas()
                }
            }
            if !measured.isEmpty,
               !Task.isCancelled,
               self.masteringAtlasRunToken == runToken,
               self.isWaveLLibraryCurrent(expectedGeneration: expectedGeneration, expectedDBID: expectedDBID) {
                try? await targetDB.updateDynamicRange(measured)
                guard !Task.isCancelled,
                      self.masteringAtlasRunToken == runToken,
                      self.isWaveLLibraryCurrent(expectedGeneration: expectedGeneration, expectedDBID: expectedDBID) else {
                    return
                }
                self.applyMeasuredDynamicRange(measured)
            }
            if !Task.isCancelled,
               self.masteringAtlasRunToken == runToken,
               self.isWaveLLibraryCurrent(expectedGeneration: expectedGeneration, expectedDBID: expectedDBID) {
                await self.refreshMasteringAtlas()
                self.showMeasuredToast(failed: failedCount, total: missing.count)
            }
        }
    }

    func showMeasuredToast(failed: Int, total: Int) {
        showToast(
            String(localized: "Measured \(total - failed) of \(total) Tracks"),
            detail: failed > 0 ? String(localized: "\(failed) could not be measured. They may be silent or damaged.") : nil
        )
    }

    func cancelMasteringAtlasMeasurement() {
        if let primary = primaryState {
            primary.cancelMasteringAtlasMeasurement()
            return
        }
        masteringAtlasRunToken &+= 1
        masteringAtlasMeasureTask?.cancel()
        masteringAtlasMeasureTask = nil
        isMeasuringMasteringAtlas = false
        masteringAtlasMeasureProgress = nil
    }

    private nonisolated static func loadEditionWaveformBestEffort(
        for track: Track,
        analyzer: WaveformAnalyzer,
        cache: SpectralWaveformCache
    ) async -> WaveformEnvelope? {
        try? await analyzer.analyzeUnified(
            for: track,
            cache: cache,
            bins: SpectralWaveformLayout.canonicalAnalysisBuckets,
            legacyPeakBins: 360
        ).envelope
    }

    private func applyMeasuredDynamicRange(_ measured: [UUID: (dynamicRangeDR: Int, peakToLoudnessRatio: Double?)]) {
        updateTracksInMemory(measured.keys.compactMap { tracksByID[$0] }) { track in
            guard let values = measured[track.id] else { return }
            track.dynamicRangeDR = values.dynamicRangeDR
            track.peakToLoudnessRatio = values.peakToLoudnessRatio
        }
    }

    private func physicalCatalogueLabel(for track: Track) -> String? {
        let albumKey = AlbumGrouper.canonicalAlbumKey(for: track)
        for edition in physicalEditions {
            let links = physicalEditionLinksByEditionID[edition.id] ?? []
            if links.contains(where: { $0.trackID == track.id }) {
                return edition.catalogueLine
            }
        }
        if let byAlbum = physicalEditions(forAlbumKey: albumKey).first {
            return byAlbum.catalogueLine
        }
        return nil
    }

    private func resolvePhysicalCatalogueLabel(
        for track: Track,
        expectedGeneration: UInt64,
        targetDB: LibraryDatabase,
        expectedDBID: ObjectIdentifier
    ) async -> String? {
        guard isWaveLLibraryCurrent(expectedGeneration: expectedGeneration, expectedDBID: expectedDBID) else {
            return nil
        }
        if let links = try? await targetDB.fetchPhysicalEditionLinks(trackID: track.id),
           let firstLink = links.first {
            guard isWaveLLibraryCurrent(expectedGeneration: expectedGeneration, expectedDBID: expectedDBID) else {
                return nil
            }
            if let cached = physicalEditions.first(where: { $0.id == firstLink.editionID }) {
                return cached.catalogueLine
            }
            if let all = try? await targetDB.fetchAllPhysicalEditions(),
               let match = all.first(where: { $0.id == firstLink.editionID }) {
                guard isWaveLLibraryCurrent(expectedGeneration: expectedGeneration, expectedDBID: expectedDBID) else {
                    return nil
                }
                physicalEditions = all
                return match.catalogueLine
            }
        }
        guard isWaveLLibraryCurrent(expectedGeneration: expectedGeneration, expectedDBID: expectedDBID) else {
            return nil
        }
        if let local = physicalCatalogueLabel(for: track) {
            return local
        }
        let albumKey = AlbumGrouper.canonicalAlbumKey(for: track)
        if let dbEditions = try? await targetDB.fetchPhysicalEditions(albumKey: albumKey),
           let first = dbEditions.first {
            guard isWaveLLibraryCurrent(expectedGeneration: expectedGeneration, expectedDBID: expectedDBID) else {
                return nil
            }
            return first.catalogueLine
        }
        return nil
    }

    // MARK: - L2: Key & Tempo Lab ("Crate & Flow")

    /// Analyzes a single track's musical key, tuning offset (cents), and tempo on-device and stores it in SQLite.
    /// NEVER mutates tags or audio files automatically. `force` measures again even when a stored result is current.
    @discardableResult
    func analyzeHarmonicTrack(_ track: Track, force: Bool = false) async -> TrackHarmonicAnalysis? {
        if let primary = primaryState {
            return await primary.analyzeHarmonicTrack(track, force: force)
        }
        let expectedGeneration = waveLLibraryGeneration
        let targetDB = database
        let expectedDBID = ObjectIdentifier(targetDB)
        guard isWaveLLibraryCurrent(expectedGeneration: expectedGeneration, expectedDBID: expectedDBID) else {
            return nil
        }

        let attrs = try? FileManager.default.attributesOfItem(atPath: track.filePath)
        let size = (attrs?[.size] as? NSNumber)?.int64Value ?? track.fileSize
        let mtime = (attrs?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? track.dateModified.timeIntervalSince1970

        if !force,
           let cached = harmonicAnalysesByTrackID[track.id],
           cached.isFresh(fileSize: size, modificationTime: mtime) {
            return cached
        }
        if !force,
           let persisted = try? await targetDB.fetchHarmonicAnalysis(trackID: track.id),
           persisted.isFresh(fileSize: size, modificationTime: mtime) {
            guard !Task.isCancelled,
                  isWaveLLibraryCurrent(expectedGeneration: expectedGeneration, expectedDBID: expectedDBID) else {
                return nil
            }
            harmonicAnalysesByTrackID[track.id] = persisted
            return persisted
        }
        guard !Task.isCancelled,
              isWaveLLibraryCurrent(expectedGeneration: expectedGeneration, expectedDBID: expectedDBID) else {
            return nil
        }
        guard !track.isOffline, !track.isCorrupt else { return nil }
        do {
            let result = try await HarmonicKeyAnalyzer().analyze(track: track)
            guard !Task.isCancelled,
                  isWaveLLibraryCurrent(expectedGeneration: expectedGeneration, expectedDBID: expectedDBID) else {
                return nil
            }
            try? await targetDB.upsertHarmonicAnalysis(result)
            guard !Task.isCancelled,
                  isWaveLLibraryCurrent(expectedGeneration: expectedGeneration, expectedDBID: expectedDBID) else {
                return nil
            }
            harmonicAnalysesByTrackID[track.id] = result
            return result
        } catch {
            return nil
        }
    }

    /// Hydrates stored harmonic analyses for `trackIDs` from SQLite into `harmonicAnalysesByTrackID`.
    func loadHarmonicAnalyses(for trackIDs: [UUID]) async {
        if let primary = primaryState {
            await primary.loadHarmonicAnalyses(for: trackIDs)
            return
        }
        guard !trackIDs.isEmpty else { return }
        let expectedGeneration = waveLLibraryGeneration
        let targetDB = database
        let expectedDBID = ObjectIdentifier(targetDB)
        guard isWaveLLibraryCurrent(expectedGeneration: expectedGeneration, expectedDBID: expectedDBID) else {
            return
        }
        if let fetched = try? await targetDB.fetchHarmonicAnalyses(trackIDs: trackIDs) {
            guard !Task.isCancelled,
                  isWaveLLibraryCurrent(expectedGeneration: expectedGeneration, expectedDBID: expectedDBID) else {
                return
            }
            // Assigned once: every change draws the pages that show keys again.
            if !fetched.isEmpty { harmonicAnalysesByTrackID.merge(fetched) { _, new in new } }
        }
    }

    /// Hydrates stored `sonic_features.energy` values for uncached `trackIDs` into `sonicEnergyByTrackID`
    /// so `Steady`, `Rise`, and `Arc` flow contours reflect real acoustic energy measurements.
    func hydrateSonicEnergiesIfNeeded(for trackIDs: [UUID]) async {
        if let primary = primaryState {
            await primary.hydrateSonicEnergiesIfNeeded(for: trackIDs)
            return
        }
        var uniqueMissing: [UUID] = []
        var seen = Set<UUID>()
        for id in trackIDs {
            if sonicEnergyByTrackID[id] == nil && seen.insert(id).inserted {
                uniqueMissing.append(id)
            }
        }
        guard !uniqueMissing.isEmpty else { return }

        let expectedGeneration = waveLLibraryGeneration
        let targetDB = database
        let expectedDBID = ObjectIdentifier(targetDB)
        guard isWaveLLibraryCurrent(expectedGeneration: expectedGeneration, expectedDBID: expectedDBID) else {
            return
        }
        guard let fetched = try? await targetDB.fetchSonicEnergies(trackIDs: uniqueMissing) else { return }
        guard !Task.isCancelled,
              isWaveLLibraryCurrent(expectedGeneration: expectedGeneration, expectedDBID: expectedDBID),
              !fetched.isEmpty else {
            return
        }
        for (id, energy) in fetched {
            guard energy.isFinite else { continue }
            sonicEnergyByTrackID[id] = min(1.0, max(0.0, energy))
        }
    }

    /// Finds key and tempo of the songs that have none yet: of these songs, or of the whole library.
    func analyzeMissingHarmonicTracks(ids: [UUID]? = nil) {
        if let primary = primaryState {
            primary.analyzeMissingHarmonicTracks(ids: ids)
            return
        }
        harmonicAnalysisTask?.cancel()
        let expectedGeneration = waveLLibraryGeneration
        let targetDB = database
        let expectedDBID = ObjectIdentifier(targetDB)

        isAnalyzingHarmonicLibrary = true
        let work = runningWork.begin(String(localized: "Finding keys and tempos…")) { [weak self] in
            self?.cancelHarmonicLibraryAnalysis()
        }
        harmonicAnalysisTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                self.runningWork.end(work)
                if self.isWaveLLibraryCurrent(expectedGeneration: expectedGeneration, expectedDBID: expectedDBID) {
                    self.isAnalyzingHarmonicLibrary = false
                    self.harmonicAnalysisProgress = nil
                }
            }
            let songs: [Track]
            if let ids {
                var seen: Set<UUID> = []
                songs = await self.resolveFullTracks(ids: ids.filter { seen.insert($0).inserted })
            } else {
                songs = (try? await self.wholeLibraryTracks()) ?? []
            }
            let candidates = songs.filter { !$0.isOffline && !$0.isCorrupt }
            guard !Task.isCancelled,
                  self.isWaveLLibraryCurrent(expectedGeneration: expectedGeneration, expectedDBID: expectedDBID) else {
                return
            }
            let existing = (try? await targetDB.fetchHarmonicAnalyses(trackIDs: candidates.map(\.id))) ?? [:]
            guard !Task.isCancelled,
                  self.isWaveLLibraryCurrent(expectedGeneration: expectedGeneration, expectedDBID: expectedDBID) else {
                return
            }
            for (id, record) in existing {
                self.harmonicAnalysesByTrackID[id] = record
            }
            let missing = candidates.filter { track in
                guard let record = existing[track.id] else { return true }
                return !record.isFresh(fileSize: track.fileSize, modificationTime: track.dateModified.timeIntervalSince1970)
            }
            guard !missing.isEmpty else {
                self.showToast(String(localized: "All tracks already scanned"))
                return
            }
            self.harmonicAnalysisProgress = (0, missing.count)
            work.set(done: 0, total: missing.count)

            let analyzer = HarmonicKeyAnalyzer()
            var batch: [TrackHarmonicAnalysis] = []
            var failedCount = 0
            for (idx, track) in missing.enumerated() {
                if Task.isCancelled || !self.isWaveLLibraryCurrent(expectedGeneration: expectedGeneration, expectedDBID: expectedDBID) {
                    break
                }
                let result = try? await analyzer.analyze(track: track)
                guard !Task.isCancelled,
                      self.isWaveLLibraryCurrent(expectedGeneration: expectedGeneration, expectedDBID: expectedDBID) else {
                    break
                }
                if let result {
                    batch.append(result)
                    self.harmonicAnalysesByTrackID[track.id] = result
                } else {
                    failedCount += 1
                }
                self.harmonicAnalysisProgress = (idx + 1, missing.count)
                work.set(done: idx + 1)
                if batch.count >= 12 {
                    guard !Task.isCancelled,
                          self.isWaveLLibraryCurrent(expectedGeneration: expectedGeneration, expectedDBID: expectedDBID) else {
                        break
                    }
                    try? await targetDB.upsertHarmonicAnalyses(batch)
                    guard !Task.isCancelled,
                          self.isWaveLLibraryCurrent(expectedGeneration: expectedGeneration, expectedDBID: expectedDBID) else {
                        break
                    }
                    batch.removeAll(keepingCapacity: true)
                }
            }
            if !batch.isEmpty,
               !Task.isCancelled,
               self.isWaveLLibraryCurrent(expectedGeneration: expectedGeneration, expectedDBID: expectedDBID) {
                try? await targetDB.upsertHarmonicAnalyses(batch)
            }
            if !Task.isCancelled,
               self.isWaveLLibraryCurrent(expectedGeneration: expectedGeneration, expectedDBID: expectedDBID) {
                self.showMeasuredToast(failed: failedCount, total: missing.count)
            }
        }
    }

    func cancelHarmonicLibraryAnalysis() {
        if let primary = primaryState {
            primary.cancelHarmonicLibraryAnalysis()
            return
        }
        harmonicAnalysisTask?.cancel()
        harmonicAnalysisTask = nil
        isAnalyzingHarmonicLibrary = false
        harmonicAnalysisProgress = nil
    }

    /// Returns cached on-device harmonic analysis for `trackID`, if present.
    func harmonicAnalysis(for trackID: UUID) -> TrackHarmonicAnalysis? {
        if let primary = primaryState {
            return primary.harmonicAnalysis(for: trackID)
        }
        return harmonicAnalysesByTrackID[trackID]
    }

    /// Effective musical key for UI display: the measurement, or the file's tag when that is missing or unsure.
    func resolvedHarmonicKey(for track: Track) -> HarmonicKey? {
        Self.effectiveHarmonics(for: track, analysis: harmonicAnalysis(for: track.id)).key
    }

    /// Effective BPM for UI display: the measurement, or the file's tag when that is missing or unsure.
    func resolvedBPM(for track: Track) -> Double? {
        Self.effectiveHarmonics(for: track, analysis: harmonicAnalysis(for: track.id)).bpm
    }

    nonisolated static let minimumHarmonicConfidence = 0.35

    /// Picks key and tempo for `track`. A measurement below 35% confidence is close to a guess,
    /// so it never replaces a tag the user already has.
    internal nonisolated static func effectiveHarmonics(
        for track: Track,
        analysis: TrackHarmonicAnalysis?
    ) -> EffectiveHarmonics {
        let minimumConfidence = minimumHarmonicConfidence
        let taggedKey = track.musicalKey.flatMap(HarmonicKey.parse)
        let taggedBPM = track.bpm.map(Double.init)
        var result = EffectiveHarmonics(
            key: taggedKey,
            keyConfidence: taggedKey != nil ? 1.0 : 0.0,
            isKeyFromTag: taggedKey != nil,
            bpm: taggedBPM,
            bpmConfidence: taggedBPM != nil ? 1.0 : 0.0
        )
        guard let analysis else { return result }
        if let measured = analysis.key, taggedKey == nil || analysis.confidence >= minimumConfidence {
            result.key = measured
            result.keyConfidence = analysis.confidence
            result.isKeyFromTag = false
        }
        if let measured = analysis.bpm, taggedBPM == nil || analysis.bpmConfidence >= minimumConfidence {
            result.bpm = taggedBPM.flatMap { isSameTempo($0, inAnotherOctave: measured) ? $0 : nil } ?? measured
            result.bpmConfidence = analysis.bpmConfidence
        }
        return result
    }

    /// The measurement cannot tell 85 from 170 beats per minute, so a tag that says exactly half or double is right.
    private nonisolated static func isSameTempo(_ tagged: Double, inAnotherOctave measured: Double) -> Bool {
        guard tagged > 0, measured > 0 else { return false }
        let octaves = abs(log2(tagged / measured))
        return abs(octaves - 1) < 0.06
    }

    /// Library key counts across all 24 keys (real measured + tagged counts for the Braun Camelot dial).
    /// Reads every song, so it runs away from the main thread.
    func libraryHarmonicKeyCounts() async -> [HarmonicKey: Int] {
        if allTracks.isEmpty, libraryStats.totalTracks > 0 {
            // A large library is not in memory.
            return (try? await database.countSongsByKey(minimumConfidence: Self.minimumHarmonicConfidence)) ?? [:]
        }
        let tracks = allTracks, analyses = harmonicAnalysesByTrackID
        return await Task.detached(priority: .utility) {
            var counts: [HarmonicKey: Int] = [:]
            for index in tracks.indices {
                if let key = Self.effectiveHarmonics(for: tracks[index], analysis: analyses[tracks[index].id]).key {
                    counts[key, default: 0] += 1
                }
            }
            return counts
        }.value
    }

    private func buildHarmonicProfiles(for tracks: [Track]) -> [HarmonicTrackProfile] {
        tracks.map { track in
            let energy = sonicEnergyByTrackID[track.id] ?? 0.5
            if let analysis = harmonicAnalysesByTrackID[track.id] {
                let resolved = Self.effectiveHarmonics(for: track, analysis: analysis)
                return HarmonicTrackProfile(
                    trackID: track.id,
                    key: resolved.key,
                    keyConfidence: resolved.keyConfidence,
                    tuningCents: analysis.tuningCents,
                    bpm: resolved.bpm,
                    bpmConfidence: resolved.bpmConfidence,
                    energy: energy
                )
            }
            return HarmonicTrackProfile(track: track, energy: energy)
        }
    }

    private func partitionResolvedTailTracks(_ tailIDs: [UUID]) -> (resolved: [Track], unresolved: [UUID]) {
        var resolved: [Track] = []
        var unresolved: [UUID] = []
        resolved.reserveCapacity(tailIDs.count)
        for id in tailIDs {
            if let track = queuedTrack(for: id) {
                resolved.append(track)
            } else {
                unresolved.append(id)
            }
        }
        return (resolved, unresolved)
    }

    /// Reorders `tracks` by `plan.orderedIndices`, guaranteeing every occurrence (including duplicate track IDs
    /// like `[A, B, B, C]`) is preserved with zero dropped items.
    internal nonisolated static func reorderedTrackIDs(
        for tracks: [Track],
        using plan: HarmonicFlowPlan
    ) -> [UUID] {
        guard !tracks.isEmpty else { return [] }
        let indices = plan.orderedIndices
        if indices.count == tracks.count {
            var seen = Array(repeating: false, count: tracks.count)
            var valid = true
            var ordered: [UUID] = []
            ordered.reserveCapacity(tracks.count)
            for idx in indices {
                guard tracks.indices.contains(idx), !seen[idx] else {
                    valid = false
                    break
                }
                seen[idx] = true
                ordered.append(tracks[idx].id)
            }
            if valid {
                return ordered
            }
        }

        // Defensive occurrence-preserving fallback
        var remainingByID: [UUID: [Int]] = [:]
        for (idx, track) in tracks.enumerated() {
            remainingByID[track.id, default: []].append(idx)
        }
        var used = Array(repeating: false, count: tracks.count)
        var fallback: [UUID] = []
        fallback.reserveCapacity(tracks.count)
        for id in plan.orderedTrackIDs {
            if var bucket = remainingByID[id], !bucket.isEmpty {
                let idx = bucket.removeFirst()
                remainingByID[id] = bucket
                used[idx] = true
                fallback.append(tracks[idx].id)
            }
        }
        for (idx, track) in tracks.enumerated() where !used[idx] {
            fallback.append(track.id)
        }
        return fallback
    }

    /// Builds a deterministic harmonic flow plan for `tracks` using stored analyses, tag fallbacks, and energy.
    func computeHarmonicFlow(
        tracks: [Track],
        startingWith startTrackID: UUID? = nil,
        shape: HarmonicFlowShape = .steady,
        seed: UInt64 = HarmonicFlowPlanner.defaultSeed
    ) -> HarmonicFlowPlan {
        if let primary = primaryState {
            return primary.computeHarmonicFlow(tracks: tracks, startingWith: startTrackID, shape: shape, seed: seed)
        }
        let profiles = buildHarmonicProfiles(for: tracks)
        return HarmonicFlowPlanner.plan(
            profiles: profiles,
            startingWith: startTrackID,
            shape: shape,
            seed: seed
        )
    }

    /// Hydrates real `sonic_features.energy` and harmonic records from SQLite, then plans harmonic flow
    /// off `@MainActor` so large playlists/queues never hitch the UI thread.
    func computeHarmonicFlowAsync(
        tracks: [Track],
        startingWith startTrackID: UUID? = nil,
        shape: HarmonicFlowShape = .steady,
        seed: UInt64 = HarmonicFlowPlanner.defaultSeed
    ) async -> HarmonicFlowPlan {
        if let primary = primaryState {
            return await primary.computeHarmonicFlowAsync(tracks: tracks, startingWith: startTrackID, shape: shape, seed: seed)
        }
        let ids = tracks.map(\.id)
        await loadHarmonicAnalyses(for: ids)
        await hydrateSonicEnergiesIfNeeded(for: ids)
        let profiles = buildHarmonicProfiles(for: tracks)
        return await Task.detached(priority: .userInitiated) {
            HarmonicFlowPlanner.plan(
                profiles: profiles,
                startingWith: startTrackID,
                shape: shape,
                seed: seed
            )
        }.value
    }

    private func applyHarmonicFlowPlan(
        _ plan: HarmonicFlowPlan,
        prefixIDs: [UUID],
        tailTracks: [Track],
        unresolvedTail: [UUID],
        currentIDs: [UUID],
        shape: HarmonicFlowShape
    ) -> HarmonicFlowPlan {
        let reorderedTail = Self.reorderedTrackIDs(for: tailTracks, using: plan)
        let reordered = prefixIDs + reorderedTail + unresolvedTail

        guard reordered != currentIDs else { return plan }

        let previous = queueManager.snapshot()
        var updated = previous
        updated.queue = reordered
        updated.originalOrder = reordered
        queueManager.restore(from: updated)
        syncQueueSnapshot()
        preloadNextInEngine()
        pushQueueMutationUndo(actionName: String(localized: "Arrange Queue by Flow"), previous: previous)
        showToast(
            String(localized: "Queue Arranged by Flow"),
            detail: String(localized: "\(shape.displayName) · \(plan.smoothCount) smooth, \(plan.workableCount) workable")
        )
        return plan
    }

    /// Reorders the active play queue by harmonic flow with full Undo & Redo support (`undoQueueMutation`,
    /// `redoQueueMutation`, & `undoManager`), preserving every duplicate occurrence via `plan.orderedIndices`.
    /// Never writes tags to audio files.
    @discardableResult
    func arrangeQueueByHarmonicFlow(shape: HarmonicFlowShape = .steady) -> HarmonicFlowPlan? {
        if let primary = primaryState {
            return primary.arrangeQueueByHarmonicFlow(shape: shape)
        }
        let currentIDs = queueManager.queue
        guard currentIDs.count >= 2 else { return nil }

        let anchorIndex = queueManager.currentIndex.flatMap { currentIDs.indices.contains($0) ? $0 : nil } ?? 0
        let prefixIDs = Array(currentIDs.prefix(anchorIndex))
        let tailIDs = Array(currentIDs.dropFirst(anchorIndex))
        let (tailTracks, unresolvedTail) = partitionResolvedTailTracks(tailIDs)
        guard tailTracks.count >= 2 else { return nil }

        let startID = (queueManager.currentIndex != nil) ? tailTracks.first?.id : nil
        let plan = computeHarmonicFlow(tracks: tailTracks, startingWith: startID, shape: shape)
        return applyHarmonicFlowPlan(
            plan,
            prefixIDs: prefixIDs,
            tailTracks: tailTracks,
            unresolvedTail: unresolvedTail,
            currentIDs: currentIDs,
            shape: shape
        )
    }

    /// Asynchronously hydrates stored harmonic analyses & `sonic_features.energy`, runs `HarmonicFlowPlanner`
    /// off `@MainActor`, and applies the occurrence-preserving queue reorder with full Undo/Redo support.
    @discardableResult
    func arrangeQueueByHarmonicFlowAsync(shape: HarmonicFlowShape = .steady) async -> HarmonicFlowPlan? {
        if let primary = primaryState {
            return await primary.arrangeQueueByHarmonicFlowAsync(shape: shape)
        }
        let expectedGeneration = waveLLibraryGeneration
        let targetDB = database
        let expectedDBID = ObjectIdentifier(targetDB)
        guard isWaveLLibraryCurrent(expectedGeneration: expectedGeneration, expectedDBID: expectedDBID) else {
            return nil
        }

        let initialIDs = queueManager.queue
        guard initialIDs.count >= 2 else { return nil }
        let initialAnchor = queueManager.currentIndex.flatMap { initialIDs.indices.contains($0) ? $0 : nil } ?? 0
        let hydrationIDs = Array(initialIDs.dropFirst(initialAnchor))
        await loadHarmonicAnalyses(for: hydrationIDs)
        await hydrateSonicEnergiesIfNeeded(for: hydrationIDs)

        guard !Task.isCancelled,
              isWaveLLibraryCurrent(expectedGeneration: expectedGeneration, expectedDBID: expectedDBID) else {
            return nil
        }

        let currentIDs = queueManager.queue
        guard currentIDs.count >= 2 else { return nil }
        let anchorIndex = queueManager.currentIndex.flatMap { currentIDs.indices.contains($0) ? $0 : nil } ?? 0
        let prefixIDs = Array(currentIDs.prefix(anchorIndex))
        let tailIDs = Array(currentIDs.dropFirst(anchorIndex))
        let (tailTracks, unresolvedTail) = partitionResolvedTailTracks(tailIDs)
        guard tailTracks.count >= 2 else { return nil }

        let startID = (queueManager.currentIndex != nil) ? tailTracks.first?.id : nil
        let profiles = buildHarmonicProfiles(for: tailTracks)

        let plan: HarmonicFlowPlan = await Task.detached(priority: .userInitiated) {
            HarmonicFlowPlanner.plan(
                profiles: profiles,
                startingWith: startID,
                shape: shape,
                seed: HarmonicFlowPlanner.defaultSeed
            )
        }.value

        guard !Task.isCancelled,
              isWaveLLibraryCurrent(expectedGeneration: expectedGeneration, expectedDBID: expectedDBID),
              queueManager.queue == currentIDs else {
            return nil
        }

        return applyHarmonicFlowPlan(
            plan,
            prefixIDs: prefixIDs,
            tailTracks: tailTracks,
            unresolvedTail: unresolvedTail,
            currentIDs: currentIDs,
            shape: shape
        )
    }

    /// Strictly opt-in write-back of detected key & BPM values into tags through `requestTagEditCommit`
    /// (honoring First-Tag-Edit policy prompt, Safe Tag Writing, and Snapshot Undo).
    @discardableResult
    func requestWriteHarmonicTags(for tracks: [Track]) async -> TagEditCommitOutcome {
        if let primary = primaryState {
            return await primary.requestWriteHarmonicTags(for: tracks)
        }
        var updatedTracks: [Track] = []
        for track in tracks {
            guard let analysis = harmonicAnalysesByTrackID[track.id] else { continue }
            var copy = tracksByID[track.id] ?? track
            var changed = false
            if let key = analysis.key {
                let code = key.camelotCode
                if copy.musicalKey != code {
                    copy.musicalKey = code
                    changed = true
                }
            }
            if let bpm = analysis.bpm, bpm > 0 {
                let rounded = Int(clamped: bpm.rounded())
                if copy.bpm != rounded {
                    copy.bpm = rounded
                    changed = true
                }
            }
            if changed {
                updatedTracks.append(copy)
            }
        }
        guard !updatedTracks.isEmpty else {
            return .committed(false)
        }
        return await requestTagEditCommit(
            updatedTracks: updatedTracks,
            operationName: String(localized: "Write Detected Key & BPM")
        )
    }

    // MARK: - L3: Album Sessions ("Sides" and "Heard in Full")

    /// Starts an end-to-end Album Session, locking shuffle, crossfade, skip-silence, and repeat off
    /// while preserving prior playback settings for restoration on exit.
    func startAlbumSession(
        albumKey: String,
        title: String,
        artist: String,
        tracks: [Track],
        medium: AlbumSideMedium = .vinylLP12,
        pauseAtSideBreak: Bool = false
    ) async {
        if let primary = primaryState {
            await primary.startAlbumSession(
                albumKey: albumKey,
                title: title,
                artist: artist,
                tracks: tracks,
                medium: medium,
                pauseAtSideBreak: pauseAtSideBreak
            )
            return
        }
        let ordered = EditionMatcher.playOrder(tracks)
        guard !ordered.isEmpty else { return }

        if activeAlbumSessionTracker != nil {
            _ = await endAlbumSession()
        }

        let plan = AlbumSessionPlanner.plan(tracks: ordered, medium: medium)
        let prevCrossfade = max(preferences.crossfadeSeconds, playbackEngine.crossfadeSeconds)
        let prevState = AlbumSessionPlaybackState(
            shuffleEnabled: shuffleMode != .off,
            crossfadeEnabled: prevCrossfade > 0.05,
            skipSilenceEnabled: preferences.transitionIntelligence.skipSilenceEnabled,
            repeatMode: repeatMode.rawValue
        )
        activeAlbumSessionSavedCrossfadeSeconds = prevCrossfade
        activeAlbumSessionSavedShuffleMode = shuffleMode
        activeAlbumSessionPauseAtSideBreak = pauseAtSideBreak
        activeAlbumSessionWasBitPerfect = nil

        // Lock session playback controls off
        shuffleMode = .off
        repeatMode = .off
        preferences.crossfadeSeconds = 0.0
        playbackEngine.crossfadeSeconds = 0.0
        var ti = preferences.transitionIntelligence
        ti.skipSilenceEnabled = false
        preferences.transitionIntelligence = ti
        playbackEngine.transitionIntelligence = ti

        let summary = buildAlbumSessionSignalPathSummary(tracks: ordered)
        var tracker = AlbumSessionTracker(
            albumKey: albumKey,
            albumTitle: title,
            albumArtist: artist,
            plan: plan,
            startedAt: Date(),
            previousPlaybackState: prevState,
            signalPathSummary: summary
        )
        if let firstID = plan.orderedTrackIDs.first {
            tracker.trackStarted(firstID, at: Date())
            playbackProgress.albumSessionSideRemainingSeconds = tracker.plan.remainingSecondsOnSide(
                forTrackID: firstID,
                elapsedInTrack: 0
            )
        } else {
            playbackProgress.albumSessionSideRemainingSeconds = nil
        }
        publishAlbumSessionTracker(tracker)

        invalidateContinuousAutoDJ(clearSelectedSource: true)
        autoDJPreviewTask?.cancel()
        cacheResolvedTracks(ordered)
        let metaMap = tracksByID(including: ordered)
        queueManager.replaceQueue(plan.orderedTrackIDs, startAt: 0, tracksByID: metaMap, preserveOrder: true)
        syncQueueSnapshot()

        if let first = ordered.first {
            if FileManager.default.fileExists(atPath: first.filePath) {
                await startPlaybackOfCurrentQueueTrack()
                if var updatedTracker = activeAlbumSessionTracker, updatedTracker.albumKey == albumKey {
                    updatedTracker.signalPathSummary = buildAlbumSessionSignalPathSummary(tracks: ordered)
                    publishAlbumSessionTracker(updatedTracker)
                }
            } else {
                currentTrack = first
                preloadNextInEngine()
            }
        }
        showToast(String(localized: "Album Session Started"), detail: "\(title) · \(countText(plan.sides.count, "side"))")
    }

    /// The side that is playing during an active Album Session: 0 for side A or disc 1, 1 for side B or disc 2, …
    var activeAlbumSessionSideIndex: Int? {
        if let primary = primaryState { return primary.activeAlbumSessionSideIndex }
        guard let tracker = activeAlbumSessionTracker, tracker.isActive else { return nil }
        if let trackID = currentTrack?.id, let side = tracker.plan.side(containingTrackID: trackID) { return side.index }
        return tracker.plan.sides.first?.index
    }

    /// Current side glance label during an active Album Session, e.g. `"Side A · 2 of 5"`.
    var activeAlbumSessionSideLabel: String? {
        if let primary = primaryState { return primary.activeAlbumSessionSideLabel }
        guard let tracker = activeAlbumSessionTracker, tracker.isActive else { return nil }
        if let trackID = currentTrack?.id, let glance = tracker.plan.glanceLabel(forTrackID: trackID) {
            return glance
        }
        return tracker.plan.sides.first?.label
    }

    /// Remaining duration in seconds on the current side during an active Album Session.
    var activeAlbumSessionSideRemainingSeconds: Double? {
        if let primary = primaryState { return primary.activeAlbumSessionSideRemainingSeconds }
        if let live = playbackProgress.albumSessionSideRemainingSeconds {
            return live
        }
        guard let tracker = liveAlbumSessionTracker ?? activeAlbumSessionTracker, tracker.isActive else { return nil }
        guard let trackID = currentTrack?.id else { return nil }
        return tracker.plan.remainingSecondsOnSide(
            forTrackID: trackID,
            elapsedInTrack: playbackProgress.currentTimeSeconds
        )
    }

    /// Active `AlbumSide` containing `currentTrack` (or `nil` outside an Album Session).
    var activeAlbumSessionCurrentSide: AlbumSide? {
        if let primary = primaryState { return primary.activeAlbumSessionCurrentSide }
        guard let tracker = liveAlbumSessionTracker ?? activeAlbumSessionTracker, tracker.isActive, let trackID = currentTrack?.id else { return nil }
        return tracker.plan.side(containingTrackID: trackID)
    }

    private func publishAlbumSessionTracker(_ tracker: AlbumSessionTracker?) {
        liveAlbumSessionTracker = tracker
        isPublishingAlbumSessionTracker = true
        activeAlbumSessionTracker = tracker
        isPublishingAlbumSessionTracker = false
    }

    /// Feeds track playback progress into the active `AlbumSessionTracker`.
    /// Updates `playbackProgress.albumSessionSideRemainingSeconds` on every sub-second tick and only
    /// mutates `@Published activeAlbumSessionTracker` when track/side/completion/skip/order state changes.
    func recordAlbumSessionProgress(
        trackID: UUID,
        positionSeconds: Double,
        durationSeconds: Double,
        at date: Date = Date()
    ) {
        if let primary = primaryState {
            primary.recordAlbumSessionProgress(trackID: trackID, positionSeconds: positionSeconds, durationSeconds: durationSeconds, at: date)
            return
        }
        guard var tracker = liveAlbumSessionTracker ?? activeAlbumSessionTracker, tracker.isActive else { return }
        // Judge the live signal, not the settings. The first moments of a track are skipped while the device settles.
        if positionSeconds >= 2.0, activeAlbumSessionWasBitPerfect != false {
            activeAlbumSessionWasBitPerfect = (signalPath.badge == .bitPerfect)
        }
        let previousCurrentIndex = tracker.currentIndex
        let previousTracksHeard = tracker.tracksHeard
        let previousIsHeardInFull = tracker.isHeardInFull
        let previousSkippedCount = tracker.skippedCount
        let previousOutOfOrder = tracker.outOfOrder
        let previousSideBreaks = tracker.sideBreaks
        let previousPausedAt = tracker.pausedAt
        let previousEndedAt = tracker.endedAt
        let previousSideIndex: Int? = tracker.currentIndex.flatMap { idx in
            guard tracker.plan.entries.indices.contains(idx) else { return nil }
            return tracker.plan.side(containingTrackID: tracker.plan.entries[idx].trackID)?.index
        }
        let targetSideIndex = tracker.plan.side(containingTrackID: trackID)?.index

        if let curIdx = tracker.currentIndex,
           tracker.plan.entries.indices.contains(curIdx),
           tracker.plan.entries[curIdx].trackID != trackID {
            tracker.trackStarted(trackID, at: date)
        } else if tracker.currentIndex == nil {
            tracker.trackStarted(trackID, at: date)
        }
        tracker.progress(trackID, positionSeconds: positionSeconds, durationSeconds: durationSeconds, at: date)
        liveAlbumSessionTracker = tracker

        let remaining = tracker.plan.remainingSecondsOnSide(
            forTrackID: trackID,
            elapsedInTrack: positionSeconds
        )
        if playbackProgress.albumSessionSideRemainingSeconds != remaining {
            playbackProgress.albumSessionSideRemainingSeconds = remaining
        }

        let structuralStateChanged = tracker.currentIndex != previousCurrentIndex
            || targetSideIndex != previousSideIndex
            || tracker.tracksHeard != previousTracksHeard
            || tracker.isHeardInFull != previousIsHeardInFull
            || tracker.skippedCount != previousSkippedCount
            || tracker.outOfOrder != previousOutOfOrder
            || tracker.sideBreaks != previousSideBreaks
            || tracker.pausedAt != previousPausedAt
            || tracker.endedAt != previousEndedAt
        if structuralStateChanged {
            publishAlbumSessionTracker(tracker)
        }

        if activeAlbumSessionPauseAtSideBreak,
           let prevSide = previousSideIndex,
           let nextSide = targetSideIndex,
           nextSide == prevSide + 1,
           playbackStatus == .playing {
            playbackEngine.pause()
            showToast(String(localized: "Side Break"), detail: tracker.plan.sides[safe: nextSide]?.label ?? String(localized: "Turn record over"))
        }
    }

    func recordAlbumSessionSkip(trackID: UUID, at date: Date = Date()) {
        if let primary = primaryState {
            primary.recordAlbumSessionSkip(trackID: trackID, at: date)
            return
        }
        guard var tracker = liveAlbumSessionTracker ?? activeAlbumSessionTracker, tracker.isActive else { return }
        tracker.skipped(trackID, at: date)
        publishAlbumSessionTracker(tracker)
    }

    internal func handleAlbumSessionCurrentTrackChanged(_ track: Track?) {
        guard var tracker = liveAlbumSessionTracker ?? activeAlbumSessionTracker, tracker.isActive, let track else { return }
        let prevSide = tracker.currentIndex.flatMap { idx -> Int? in
            guard tracker.plan.entries.indices.contains(idx) else { return nil }
            return tracker.plan.side(containingTrackID: tracker.plan.entries[idx].trackID)?.index
        }
        let nextSide = tracker.plan.side(containingTrackID: track.id)?.index
        tracker.trackStarted(track.id, at: Date())
        publishAlbumSessionTracker(tracker)
        playbackProgress.albumSessionSideRemainingSeconds = tracker.plan.remainingSecondsOnSide(
            forTrackID: track.id,
            elapsedInTrack: playbackProgress.currentTimeSeconds
        )
        if activeAlbumSessionPauseAtSideBreak,
           let prevSide,
           let nextSide,
           nextSide == prevSide + 1,
           playbackStatus == .playing {
            playbackEngine.pause()
        }
    }

    internal func handleAlbumSessionPlaybackStatusChanged(_ status: PlaybackStatus) {
        guard var tracker = liveAlbumSessionTracker ?? activeAlbumSessionTracker, tracker.isActive else { return }
        switch status {
        case .paused:
            tracker.paused(at: Date())
            publishAlbumSessionTracker(tracker)
        case .playing:
            tracker.resumed(at: Date())
            publishAlbumSessionTracker(tracker)
        case .stopped:
            // Do NOT end an active Album Session on raw engine `.stopped`: non-gapless natural
            // track advances briefly emit `.stopped` from `handleStreamCompleted` before
            // `handleTrackDidFinish` advances to the next track. All genuine termination paths
            // (explicit stop, queue completion, stop-after-current, queue replacement, library
            // switch, playback error, sleep expiry, and unrecoverable device loss) end explicitly.
            break
        case .loading:
            break
        }
    }

    /// Puts back the crossfade and Skip Silence values that a running Album Session switched off.
    /// Does nothing when no session is running.
    internal func restorePreSessionPlaybackSettings(in prefs: inout AppPreferences) {
        guard let tracker = liveAlbumSessionTracker ?? activeAlbumSessionTracker else { return }
        let restored = tracker.restoredPlaybackState
        prefs.crossfadeSeconds = restored.crossfadeEnabled ? (activeAlbumSessionSavedCrossfadeSeconds ?? 3.0) : 0.0
        prefs.transitionIntelligence.skipSilenceEnabled = restored.skipSilenceEnabled
    }

    /// Synchronously finishes the active Album Session tracker, clears active state, and restores
    /// prior playback controls (`shuffleMode`, `repeatMode`, `crossfadeSeconds`, `skipSilenceEnabled`).
    @discardableResult
    internal func finalizeAndRestoreActiveAlbumSession(at date: Date = Date()) -> AlbumSessionRecord? {
        guard var tracker = liveAlbumSessionTracker ?? activeAlbumSessionTracker else { return nil }
        var record = tracker.finish(at: date)
        let restored = tracker.restoredPlaybackState
        if activeAlbumSessionWasBitPerfect == true {
            record.signalPathSummary = [record.signalPathSummary, AlbumSessionRecord.bitPerfectSuffix].compactMap { $0 }.joined(separator: " ")
        }
        activeAlbumSessionWasBitPerfect = nil

        publishAlbumSessionTracker(nil)
        playbackProgress.albumSessionSideRemainingSeconds = nil
        activeAlbumSessionPauseAtSideBreak = false

        // Restore exact prior playback settings
        shuffleMode = restored.shuffleEnabled ? (activeAlbumSessionSavedShuffleMode ?? .tracks) : .off
        repeatMode = RepeatMode(rawValue: restored.repeatMode) ?? .off
        let restoredCrossfade = restored.crossfadeEnabled ? (activeAlbumSessionSavedCrossfadeSeconds ?? 3.0) : 0.0
        preferences.crossfadeSeconds = restoredCrossfade
        playbackEngine.crossfadeSeconds = restoredCrossfade
        var ti = preferences.transitionIntelligence
        ti.skipSilenceEnabled = restored.skipSilenceEnabled
        preferences.transitionIntelligence = ti
        playbackEngine.transitionIntelligence = ti

        activeAlbumSessionSavedCrossfadeSeconds = nil
        activeAlbumSessionSavedShuffleMode = nil
        return record
    }

    /// Synchronous entry point for stop/clear interrupts: immediately restores playback settings and
    /// clears `activeAlbumSessionTracker`, then persists the finished record asynchronously to the bound DB.
    internal func endAlbumSessionOnInterrupt(at date: Date = Date()) {
        if let primary = primaryState {
            primary.endAlbumSessionOnInterrupt(at: date)
            return
        }
        let expectedGeneration = waveLLibraryGeneration
        let targetDB = database
        let expectedDBID = ObjectIdentifier(targetDB)
        guard let record = finalizeAndRestoreActiveAlbumSession(at: date) else { return }
        guard isWaveLLibraryCurrent(expectedGeneration: expectedGeneration, expectedDBID: expectedDBID) else {
            return
        }
        Task { @MainActor [weak self] in
            guard let self,
                  self.isWaveLLibraryCurrent(expectedGeneration: expectedGeneration, expectedDBID: expectedDBID) else {
                return
            }
            try? await targetDB.insertAlbumSession(record)
            guard self.isWaveLLibraryCurrent(expectedGeneration: expectedGeneration, expectedDBID: expectedDBID) else {
                return
            }
            let year = Calendar.gregorianHere.component(.year, from: record.startedAt)
            await self.refreshHeardInFullSessions(year: year)
        }
    }

    /// Ends the active Album Session, persists the `AlbumSessionRecord` to SQLite, restores prior
    /// playback settings (`shuffleMode`, `repeatMode`, `crossfadeSeconds`, `skipSilenceEnabled`),
    /// and refreshes the Heard in Full ledger.
    @discardableResult
    func endAlbumSession(at date: Date = Date()) async -> AlbumSessionRecord? {
        if let primary = primaryState {
            return await primary.endAlbumSession(at: date)
        }
        let expectedGeneration = waveLLibraryGeneration
        let targetDB = database
        let expectedDBID = ObjectIdentifier(targetDB)
        guard let record = finalizeAndRestoreActiveAlbumSession(at: date) else { return nil }

        guard isWaveLLibraryCurrent(expectedGeneration: expectedGeneration, expectedDBID: expectedDBID) else {
            return record
        }
        try? await targetDB.insertAlbumSession(record)
        guard isWaveLLibraryCurrent(expectedGeneration: expectedGeneration, expectedDBID: expectedDBID) else {
            return record
        }
        let year = Calendar.gregorianHere.component(.year, from: record.startedAt)
        await refreshHeardInFullSessions(year: year)
        return record
    }

    /// Loads Heard in Full sessions for calendar `year` from SQLite.
    func refreshHeardInFullSessions(year: Int? = nil) async {
        if let primary = primaryState {
            await primary.refreshHeardInFullSessions(year: year)
            return
        }
        let expectedGeneration = waveLLibraryGeneration
        let targetDB = database
        let expectedDBID = ObjectIdentifier(targetDB)
        guard isWaveLLibraryCurrent(expectedGeneration: expectedGeneration, expectedDBID: expectedDBID) else {
            return
        }
        let targetYear = year ?? Calendar.gregorianHere.component(.year, from: Date())
        if let fetched = try? await targetDB.fetchAlbumSessions(year: targetYear, heardInFullOnly: true) {
            guard !Task.isCancelled,
                  isWaveLLibraryCurrent(expectedGeneration: expectedGeneration, expectedDBID: expectedDBID) else {
                return
            }
            heardInFullSessions = fetched
        }
    }

    /// Renders the yearly "Heard in Full" Swiss typographic index PNG.
    /// Free in `.standard`; paid `StudioLinerTreatment` finishes cleanly fall back to `.standard` when non-entitled.
    func exportHeardInFullIndexPNG(
        year: Int,
        treatment: StudioLinerTreatment = .standard,
        format: ArchiveEditionFormat = .portrait
    ) throws -> Data? {
        if let primary = primaryState {
            return try primary.exportHeardInFullIndexPNG(year: year, treatment: treatment, format: format)
        }
        let cal = Calendar.gregorianHere
        let filtered = heardInFullSessions.filter {
            $0.heardInFull && cal.component(.year, from: $0.startedAt) == year
        }
        let entries = HeardInFullIndexEntry.entries(from: filtered)
        return try ArchiveEditionRenderer.renderHeardInFullIndexPNGData(
            year: year,
            entries: entries,
            treatment: treatment,
            format: format,
            hasStudioPass: isStudioPassUnlocked
        )
    }

    /// What the album was played from and to. "Bit-perfect" is added only at the end of the session,
    /// once every track has proved it.
    private func buildAlbumSessionSignalPathSummary(tracks: [Track]) -> String? {
        var parts: [String] = []
        let firstTrack = tracks.first
        let formats = Set(tracks.map { "\($0.format.displayName) \($0.bitDepth)/\($0.sampleRate)" })
        let matchesActiveTrack = (firstTrack == nil || currentTrack?.id == firstTrack?.id)
        if formats.count > 1 {
            parts.append(String(localized: "Mixed formats"))
        } else if matchesActiveTrack, !signalPath.sourceSummary.isEmpty {
            parts.append(signalPath.sourceSummary)
        } else if let track = firstTrack {
            let khz = Double(track.sampleRate) / 1000.0
            let rate = khz.truncatingRemainder(dividingBy: 1) == 0 ? "\(Int(khz))" : shownNumber("%.1f", khz)
            parts.append(track.storedBitDepth.map { "\(track.format.displayName) \($0)/\(rate)" } ?? "\(track.format.displayName) \(rate) kHz")
        }
        if let dev = activeOutputDevice?.name, !dev.isEmpty {
            parts.append("→ \(dev)")
        }
        let joined = parts.joined(separator: " ")
        return joined.isEmpty ? nil : joined
    }

    // MARK: - L4: Collector Provenance ("Physical Shelf")

    /// Reloads all physical editions and track links from SQLite.
    func refreshPhysicalEditions() async {
        if let primary = primaryState {
            await primary.refreshPhysicalEditions()
            return
        }
        let expectedGeneration = waveLLibraryGeneration
        let targetDB = database
        let expectedDBID = ObjectIdentifier(targetDB)
        guard isWaveLLibraryCurrent(expectedGeneration: expectedGeneration, expectedDBID: expectedDBID) else {
            return
        }
        guard let fetched = try? await targetDB.fetchAllPhysicalEditions() else { return }
        guard !Task.isCancelled,
              isWaveLLibraryCurrent(expectedGeneration: expectedGeneration, expectedDBID: expectedDBID) else {
            return
        }
        var linkMap: [UUID: [PhysicalEditionLink]] = [:]
        for edition in fetched {
            guard !Task.isCancelled,
                  isWaveLLibraryCurrent(expectedGeneration: expectedGeneration, expectedDBID: expectedDBID) else {
                return
            }
            if let links = try? await targetDB.fetchPhysicalEditionLinks(editionID: edition.id) {
                linkMap[edition.id] = links
            }
        }
        guard !Task.isCancelled,
              isWaveLLibraryCurrent(expectedGeneration: expectedGeneration, expectedDBID: expectedDBID) else {
            return
        }
        physicalEditions = fetched
        physicalEditionLinksByEditionID = linkMap
    }

    /// Saves or updates a `PhysicalEdition` and replaces its linked track IDs.
    func savePhysicalEdition(
        _ edition: PhysicalEdition,
        linkedTrackIDs: [UUID] = [],
        role: PhysicalEditionLinkRole = .matchedRelease
    ) async {
        if let primary = primaryState {
            await primary.savePhysicalEdition(edition, linkedTrackIDs: linkedTrackIDs, role: role)
            return
        }
        let expectedGeneration = waveLLibraryGeneration
        let targetDB = database
        let expectedDBID = ObjectIdentifier(targetDB)
        guard isWaveLLibraryCurrent(expectedGeneration: expectedGeneration, expectedDBID: expectedDBID) else {
            return
        }
        var updated = edition
        updated.updatedAt = Date()
        let links = linkedTrackIDs.map {
            PhysicalEditionLink(editionID: updated.id, trackID: $0, role: role)
        }
        try? await targetDB.savePhysicalEdition(updated, replaceLinks: true, links: links)
        guard !Task.isCancelled,
              isWaveLLibraryCurrent(expectedGeneration: expectedGeneration, expectedDBID: expectedDBID) else {
            return
        }
        await refreshPhysicalEditions()
    }

    /// Deletes a physical edition and its links.
    func deletePhysicalEdition(id: UUID, registerUndo: Bool = true) async {
        if let primary = primaryState {
            await primary.deletePhysicalEdition(id: id, registerUndo: registerUndo)
            return
        }
        guard !isSwitchingLibrary else { return }
        let expectedGeneration = waveLLibraryGeneration
        let targetDB = database
        let expectedDBID = ObjectIdentifier(targetDB)
        guard isWaveLLibraryCurrent(expectedGeneration: expectedGeneration, expectedDBID: expectedDBID) else {
            return
        }
        var removed = physicalEditions.first(where: { $0.id == id })
        if removed == nil {
            removed = (try? await targetDB.fetchAllPhysicalEditions())?.first(where: { $0.id == id })
        }
        let capturedAlbumKey = removed?.albumKey
        let links = physicalEditionLinksByEditionID[id] ?? []
        guard !Task.isCancelled,
              !isSwitchingLibrary,
              isWaveLLibraryCurrent(expectedGeneration: expectedGeneration, expectedDBID: expectedDBID) else {
            return
        }
        try? await targetDB.deletePhysicalEdition(id: id)
        guard !Task.isCancelled,
              !isSwitchingLibrary,
              isWaveLLibraryCurrent(expectedGeneration: expectedGeneration, expectedDBID: expectedDBID) else {
            return
        }
        try? await targetDB.upsertSidecarTombstone(SidecarTombstone(
            entityKind: SidecarMergeEngine.EntityKind.physicalEdition,
            entityID: id.uuidString,
            deletedAt: Date(),
            albumKey: capturedAlbumKey
        ))
        if registerUndo, let removed {
            registerLibraryUndo(String(localized: "Delete Physical Edition")) { state in
                try? await state.database.deleteSidecarTombstone(entityKind: SidecarMergeEngine.EntityKind.physicalEdition, entityID: id.uuidString)
                // Newer than its deletion, otherwise the next sync with an iPhone deletes it again.
                var back = removed
                back.updatedAt = Date()
                try? await state.database.savePhysicalEdition(back, replaceLinks: true, links: links)
                await state.refreshPhysicalEditions()
            } redo: { state in
                await state.deletePhysicalEdition(id: id, registerUndo: false)
            }
        }
        guard !Task.isCancelled,
              !isSwitchingLibrary,
              isWaveLLibraryCurrent(expectedGeneration: expectedGeneration, expectedDBID: expectedDBID) else {
            return
        }
        await refreshPhysicalEditions()
    }

    /// Offline Discogs collection CSV import against local library tracks (zero network calls).
    @discardableResult
    func importDiscogsCollectionCSV(_ csvText: String) async throws -> DiscogsCollectionImportResult {
        if let primary = primaryState {
            return try await primary.importDiscogsCollectionCSV(csvText)
        }
        let expectedGeneration = waveLLibraryGeneration
        let targetDB = database
        let expectedDBID = ObjectIdentifier(targetDB)
        guard isWaveLLibraryCurrent(expectedGeneration: expectedGeneration, expectedDBID: expectedDBID) else {
            throw CancellationError()
        }
        let library = try await wholeLibraryTracks()
        let result = try await Task.detached(priority: .userInitiated) {
            try DiscogsCollectionCSVImporter.importCollection(csvText: csvText, libraryTracks: library)
        }.value
        if !result.editions.isEmpty {
            guard !Task.isCancelled,
                  isWaveLLibraryCurrent(expectedGeneration: expectedGeneration, expectedDBID: expectedDBID) else {
                throw CancellationError()
            }
            try await targetDB.upsertPhysicalEditions(result.editions)
        }
        let linksByEdition = Dictionary(grouping: result.links, by: \.editionID)
        for (editionID, links) in linksByEdition {
            guard !Task.isCancelled,
                  isWaveLLibraryCurrent(expectedGeneration: expectedGeneration, expectedDBID: expectedDBID) else {
                throw CancellationError()
            }
            try await targetDB.setPhysicalEditionLinks(editionID: editionID, links: links)
        }
        guard !Task.isCancelled,
              isWaveLLibraryCurrent(expectedGeneration: expectedGeneration, expectedDBID: expectedDBID) else {
            throw CancellationError()
        }
        await refreshPhysicalEditions()
        guard isWaveLLibraryCurrent(expectedGeneration: expectedGeneration, expectedDBID: expectedDBID) else {
            return result
        }
        showToast(
            String(localized: "Discogs Collection Imported"),
            detail: String(localized: "\(countText(result.editions.count, "edition")) · \(result.matches.count) matched locally")
        )
        return result
    }

    /// Convenience URL-based offline Discogs CSV import.
    @discardableResult
    func importDiscogsCollectionCSV(from url: URL) async throws -> DiscogsCollectionImportResult {
        let data = try Data(contentsOf: url)
        let text = try RFC4180CSV.decode(data)
        return try await importDiscogsCollectionCSV(text)
    }

    /// Exports all physical editions and links in lossless SonoKeep RFC 4180 CSV format.
    func exportPhysicalShelfCSV() -> String {
        if let primary = primaryState {
            return primary.exportPhysicalShelfCSV()
        }
        let allLinks = physicalEditionLinksByEditionID.values.flatMap { $0 }
        return PhysicalShelfExporter.exportCSV(editions: physicalEditions, links: allLinks)
    }

    /// Exports all physical editions and links as portable JSON.
    func exportPhysicalShelfJSON() throws -> Data {
        if let primary = primaryState {
            return try primary.exportPhysicalShelfJSON()
        }
        let allLinks = physicalEditionLinksByEditionID.values.flatMap { $0 }
        return try PhysicalShelfExporter.exportJSON(editions: physicalEditions, links: allLinks)
    }

    /// Physical editions linked to `albumKey` (accepts either `AlbumGrouper.canonicalAlbumKey` or `AlbumSummaryCardModel.id`).
    func physicalEditions(forAlbumKey albumKey: String) -> [PhysicalEdition] {
        if let primary = primaryState {
            return primary.physicalEditions(forAlbumKey: albumKey)
        }
        let normalizedTarget = Self.normalizedPhysicalAlbumLookupKey(albumKey)
        return physicalEditions.filter { edition in
            guard let key = edition.albumKey, !key.isEmpty else { return false }
            if key == albumKey { return true }
            return Self.normalizedPhysicalAlbumLookupKey(key) == normalizedTarget
        }
    }

    /// Tiny spine format glyph (`"LP"`, `"CD"`, `"C"`, `"R"`, etc.) for Record Rack when owned physically.
    func physicalEditionGlyph(forAlbumKey albumKey: String) -> String? {
        physicalEditions(forAlbumKey: albumKey).first?.format.spineGlyph
    }

    private static func normalizedPhysicalAlbumLookupKey(_ raw: String) -> String {
        let parts = raw.split(separator: "|", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 2 else {
            return AlbumGrouper.normalizeGroupingToken(raw)
        }
        let artist = AlbumGrouper.normalizeGroupingToken(parts[0])
        let baseAlbum = AlbumGrouper.stripDiscSuffix(from: parts[1]).baseTitle
        let album = AlbumGrouper.normalizeGroupingToken(baseAlbum)
        return "\(artist)|\(album)"
    }
}

private extension Array {
    subscript(safe index: Int) -> Element? {
        indices.contains(index) ? self[index] : nil
    }
}

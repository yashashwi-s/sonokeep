import XCTest
import SonoKeepTestSupport
import Foundation
import os
@testable import SonoKeepUI
@testable import SonoKeepCore
@testable import SonoKeepAudio

@MainActor
final class WaveKWorkspaceTests: XCTestCase {

    // MARK: - H1: Cold SQLite-Backed Rack -> Open Album & Return-Key Expansion

    func testH1ColdSQLiteScheduleExpandAlbumCompletesWithoutSelfCancellation() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("WaveKH1-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let state = AppState(appDataDirectory: dir, inMemory: true)
        state.preferences.hasCompletedOnboarding = true

        // Insert tracks directly into SQLite while forcing the cold SQLite-backed album path (empty album.trackIDs)
        var seeded: [Track] = []
        for idx in 1...6 {
            seeded.append(
                Track(
                    filePath: "/Users/archive/Miles Davis/Kind of Blue/\(String(format: "%02d", idx)) Track.flac",
                    format: .flac,
                    codecName: "FLAC",
                    sampleRate: 96_000,
                    bitDepth: 24,
                    channels: 2,
                    durationSeconds: 320,
                    isLossless: true,
                    isHiRes: true,
                    title: "Movement \(idx)",
                    artists: ["Miles Davis"],
                    album: "Kind of Blue",
                    albumArtists: ["Miles Davis"],
                    genres: ["Jazz"],
                    trackNumber: idx,
                    discNumber: 1,
                    year: 1959
                )
            )
        }
        try await state.database.upsertTracks(seeded)
        await state.reloadTracksFromDatabase()

        let viewModel = AlbumGridViewModel()
        // Construct a cold virtualized album card (empty trackIDs forces async SQLite loadTracks path)
        let coldCard = AlbumSummaryCardModel(
            album: "Kind of Blue",
            albumArtist: "Miles Davis",
            year: 1959,
            trackCount: 6,
            totalDurationSeconds: 1920,
            artworkHash: nil,
            isLossless: true,
            isHiRes: true,
            discCount: 1,
            representativeTrackID: seeded.first?.id,
            trackIDs: []
        )

        // Simulate Rack -> Open Album / Return key calling synchronous scheduleExpandAlbum
        viewModel.scheduleExpandAlbum(coldCard, appState: state)
        await viewModel.waitForDetailExpansionForTesting()

        XCTAssertFalse(viewModel.isLoadingExpandedTracks, "Cold SQLite-backed scheduleExpandAlbum must never self-cancel and hang loading")
        XCTAssertEqual(viewModel.expandedAlbumID, coldCard.id)
        XCTAssertEqual(viewModel.expandedAlbumTracks.count, 6, "All 6 SQLite tracks must load into the expanded album detail panel")
    }

    // MARK: - H3: Rapid Track Switching Uses One Owned Cancellable Decoder Worker

    func testH3RapidTrackSwitchingMaintainsAtMostOneConcurrentDecoderAndPublishesFinalTrack() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("WaveKH3-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let state = AppState(appDataDirectory: dir, inMemory: true)
        // The pause before decoding ends when the test says so, not when a clock does.
        let isSettled = OSAllocatedUnfairLock(initialState: false)
        state.playbackProgress.waitBeforeDecoding = {
            while !isSettled.withLock({ $0 }) { try await Task.sleep(for: .milliseconds(5)) }
        }

        var tracks: [Track] = []
        for idx in 0..<4 {
            let wavURL = dir.appendingPathComponent("track_\(idx).wav")
            try writeTestToneWAV(to: wavURL, sampleRate: 48_000, freqHz: idx == 3 ? 7_500.0 : 65.0, durationSeconds: 0.5)
            let attrs = try FileManager.default.attributesOfItem(atPath: wavURL.path)
            let t = Track(
                filePath: wavURL.path,
                fileSize: (attrs[.size] as? NSNumber)?.int64Value ?? 0,
                dateModified: (attrs[.modificationDate] as? Date) ?? Date(),
                format: .wav,
                sampleRate: 48_000,
                bitDepth: 16,
                channels: 2,
                durationSeconds: 0.5,
                title: "Tone \(idx)"
            )
            tracks.append(t)
        }
        try await state.database.upsertTracks(tracks)

        final class DecoderStats: @unchecked Sendable {
            private let lock = NSLock()
            private var active = 0
            private var maxConcurrent = 0
            private var total = 0
            func record(starting: Bool) {
                lock.withLock {
                    if starting {
                        active += 1
                        total += 1
                        maxConcurrent = max(maxConcurrent, active)
                    } else {
                        active = max(0, active - 1)
                    }
                }
            }
            var snapshot: (maxConcurrent: Int, total: Int) {
                lock.withLock { (maxConcurrent, total) }
            }
        }
        let statsBox = DecoderStats()
        WaveformAnalyzer.onDecoderLifecycleForTesting = { starting, _ in
            statsBox.record(starting: starting)
        }
        defer { WaveformAnalyzer.onDecoderLifecycleForTesting = nil }

        // Rapidly skip through tracks 0, 1, 2, settling on track 3 (7.5 kHz high tone)
        for t in tracks {
            state.currentTrack = t
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertEqual(statsBox.snapshot.total, 0, "Songs that are skipped must not be decoded")
        isSettled.withLock { $0 = true }
        await state.playbackProgress.waitForActiveAnalysisForTesting()

        let stats = statsBox.snapshot
        XCTAssertLessThanOrEqual(stats.maxConcurrent, 1, "Single owned waveform worker must never overlap decoders concurrently")
        XCTAssertEqual(stats.total, 1, "Debounce + unified single-pass pipeline must decode only the settled final track once")
        XCTAssertEqual(state.playbackProgress.spectralTrackID, tracks[3].id)
        XCTAssertEqual(state.playbackProgress.currentWaveform.count, 360)
        let bins = try XCTUnwrap(state.playbackProgress.spectralWaveformEnvelope?.spectralBins)
        XCTAssertEqual(bins.count, SpectralWaveformLayout.canonicalAnalysisBuckets)
        XCTAssertGreaterThan(bins[bins.count / 2].normalizedWeights.high, 0.85, "Published spectral envelope must belong to final track 3")
    }

    // MARK: - M1: Mac Loupe Horizontal 4× Points-Per-Second Magnification

    func testM1MacSpectralScrubLoupeProvidesExact4xHorizontalMagnification() {
        let duration = 240.0
        for timelineWidth: CGFloat in [320, 640, 1036] {
            let zoom = SpectralScrubLoupe.horizontalZoomFactor(timelineWidth: timelineWidth, magnification: 4.0)
            let timelinePtsPerSec = Double(timelineWidth) / duration
            let loupeWindowSeconds = duration / zoom
            let loupePtsPerSec = Double(SpectralScrubLoupe.canvasWidth) / loupeWindowSeconds
            XCTAssertEqual(loupePtsPerSec / timelinePtsPerSec, 4.0, accuracy: 1e-6,
                           "Mac loupe must render at exact 4.0× horizontal points-per-second for timeline width \(timelineWidth)")
        }
    }

    // MARK: - M4 & H2: Routed Built-In Preset Editing, Undo Restoration & Protected/ABX Rejection

    func testM4AndH2RoutedDeviceAndGenrePresetEditsPersistUndoAndRespectProtection() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("WaveKM4-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let state = AppState(appDataDirectory: dir, inMemory: true)
        let undoManager = UndoManager()
        state.setManualFallbackEQ(presetID: "flat", enabled: true)

        // 1. Configure Priority 2 Genre rule -> built-in "jazz" preset while manual fallback stays "flat"
        state.preferences.autoEQRouting.genreRules = [
            GenreEQRule(genreName: "Jazz", presetID: "jazz", isEnabled: true)
        ]
        state.currentTrack = Track(filePath: "/Users/music/Miles/01.flac", format: .flac, title: "So What", genres: ["Jazz"])
        state.recomputeAutoEQRouting()
        guard case .genre(let gName, let initialID, _) = state.activeAutoEQRoute.source else {
            return XCTFail("Expected active genre Auto-EQ route, got \(state.activeAutoEQRoute.source)")
        }
        XCTAssertEqual(gName, "Jazz")
        XCTAssertEqual(initialID, "jazz")

        // Edit parametric band under active built-in genre rule
        let editedBands = [EQBand(frequencyHz: 1_200, gainDb: 4.5, q: 1.5, filterType: .peaking, isEnabled: true)]
        let saved = state.commitRoutedEQEdit(
            preampDb: -1.0,
            graphicGainsDb: Array(repeating: 0.0, count: 10),
            parametricBands: editedBands,
            undoManager: undoManager,
            actionName: "Edit Parametric EQ"
        )
        XCTAssertNotNil(saved)
        // Must NOT snap back to built-in "jazz" and must NOT clobber unrelated manualFallbackPresetID ("flat")!
        XCTAssertEqual(state.activeEQPreset.parametricBands, editedBands)
        XCTAssertEqual(state.playbackEngine.equalizer.parametricBands, editedBands)
        XCTAssertEqual(state.preferences.autoEQRouting.manualFallbackPresetID, "flat", "Unrelated manual fallback preset must stay untouched")
        XCTAssertTrue(undoManager.canUndo)

        // Undo must restore the exact prior built-in genre rule and remove the live custom preset
        undoManager.undo()
        XCTAssertEqual(state.activeEQPreset.id, "jazz")
        XCTAssertEqual(state.preferences.autoEQRouting.genreRules.first?.presetID, "jazz")
        XCTAssertEqual(state.preferences.autoEQRouting.manualFallbackPresetID, "flat")

        // Redo restores the edited custom genre preset
        undoManager.redo()
        XCTAssertEqual(state.activeEQPreset.parametricBands, editedBands)

        // 2. Priority 1 Device rule -> built-in "classical" preset while manual fallback stays "flat"
        state.activeOutputDevice = AudioDeviceInfo(
            deviceID: 42,
            uid: "usb-dac-reference",
            name: "Reference USB DAC",
            manufacturer: "SonoKeep",
            transportType: .usb,
            nominalSampleRate: 96_000,
            supportedSampleRates: [44_100, 48_000, 96_000],
            outputChannels: 2,
            supportsHogMode: true,
            isDefault: true
        )
        state.preferences.autoEQRouting.deviceRules = [
            DeviceEQProfileRule(deviceUID: "usb-dac-reference", deviceName: "Reference USB DAC", action: .usePreset("classical"))
        ]
        state.recomputeAutoEQRouting()
        guard case .devicePreset(_, let devPresetID, _) = state.activeAutoEQRoute.source else {
            return XCTFail("Expected Priority 1 device preset route")
        }
        XCTAssertEqual(devPresetID, "classical")

        let dacBands = [EQBand(frequencyHz: 85, gainDb: 2.5, q: 0.9, filterType: .lowShelf, isEnabled: true)]
        let savedDAC = state.commitRoutedEQEdit(
            preampDb: -0.5,
            graphicGainsDb: Array(repeating: 0.0, count: 10),
            parametricBands: dacBands,
            undoManager: undoManager,
            actionName: "Edit Parametric EQ"
        )
        XCTAssertNotNil(savedDAC)
        XCTAssertEqual(state.activeEQPreset.parametricBands, dacBands)
        XCTAssertEqual(state.playbackEngine.equalizer.parametricBands, dacBands)
        XCTAssertEqual(state.preferences.autoEQRouting.manualFallbackPresetID, "flat", "Device rule edit must leave manual fallback untouched")

        undoManager.undo()
        XCTAssertEqual(state.activeEQPreset.id, "classical")
        if case .usePreset(let restoredID) = state.preferences.autoEQRouting.deviceRules.first?.action {
            XCTAssertEqual(restoredID, "classical")
        } else {
            XCTFail("Undo must restore device rule to built-in classical preset")
        }

        // 3. ABX blind session blocks commits cleanly without mutating active preset
        state.isABXBlindSessionActive = true
        let blocked = state.commitRoutedEQEdit(
            preampDb: 5.0,
            graphicGainsDb: Array(repeating: 3.0, count: 10),
            parametricBands: [],
            undoManager: undoManager
        )
        XCTAssertNil(blocked, "ABX blind playback must reject EQ commits")
        XCTAssertEqual(state.activeEQPreset.id, "classical")
        state.isABXBlindSessionActive = false
    }

    // MARK: - Round 3 Regressions (H2, H3 A->nil->B, M4 Collisions & Scoped Undo)

    func testH2ContinuedSliderDragAfterTrackChangeIsSuppressedAndDeferredPersistCancelsOnRouteChange() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("WaveKH2-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let state = AppState(appDataDirectory: dir, inMemory: true)
        state.setManualFallbackEQ(presetID: "flat", enabled: true)

        func liveTx() -> EQEditTransactionIdentity {
            let protected = state.playbackEngine.protectedOutputDSPStatus.isBypassed || state.isABXBlindSessionActive
            return EQEditTransactionIdentity(
                trackID: state.currentTrack?.id,
                route: state.activeAutoEQRoute,
                deviceUID: state.activeOutputDevice?.uid,
                sampleRate: state.playbackEngine.equalizer.sampleRate,
                presetID: state.activeEQPreset.id,
                presetRevision: 0,
                protected: protected,
                active: !protected && state.playbackEngine.equalizer.isEnabled && state.activeAutoEQRoute.effectiveEQEnabled
            )
        }

        // 1. Real AppState-backed: Parametric slider drag on Track A -> non-DSP ownership change (ABX blind lock)
        //    still holds our exact preview revision -> rollback MUST restore originalBand & suppress until lift.
        let originalBand = EQBand(frequencyHz: 1_000, gainDb: 0.0, q: 1.0, filterType: .peaking, isEnabled: true)
        var previewBand = originalBand
        previewBand.gainDb = 6.0
        var continuedBand = originalBand
        continuedBand.gainDb = 9.0

        let paramBasePreset = EQPreset(
            id: "user-param-base",
            name: "Param Base",
            preampDb: 0.0,
            graphicGainsDb: Array(repeating: 0.0, count: 10),
            parametricBands: [originalBand],
            isBuiltIn: false
        )
        let paramCollisionPreset = EQPreset(
            id: "user-param-collision",
            name: "Param Collision",
            preampDb: 0.0,
            graphicGainsDb: Array(repeating: 0.0, count: 10),
            parametricBands: [previewBand],
            isBuiltIn: false
        )
        state.eqPresets.append(contentsOf: [paramBasePreset, paramCollisionPreset])
        state.setManualFallbackEQ(presetID: paramBasePreset.id, enabled: true)

        let trackA = Track(filePath: "/Users/music/a.flac", format: .flac, title: "A", genres: ["Jazz"])
        let trackB = Track(filePath: "/Users/music/b.flac", format: .flac, title: "B", genres: ["Electronic"])
        state.currentTrack = trackA
        XCTAssertEqual(state.playbackEngine.equalizer.parametricBands, [originalBand])

        let session = EQConsoleEditSession()
        let txA = liveTx()
        session.beginParametricSlider(bands: [originalBand], transaction: txA, isProtected: false)
        XCTAssertTrue(session.updateParametricSlider(nextBands: [previewBand], transaction: txA, isProtected: false, engine: state.playbackEngine.equalizer))
        XCTAssertEqual(state.playbackEngine.equalizer.parametricBands, [previewBand])

        // Ownership changes without rewriting DSP (ABX blind lock) -> configurationVersion still matches previewVersion -> restores originalBand!
        state.isABXBlindSessionActive = true
        let txProtected = liveTx()
        var resynced = false
        session.handleOwnershipChange(newTransaction: txProtected, engine: state.playbackEngine.equalizer) { resynced = true }
        XCTAssertTrue(resynced)
        XCTAssertEqual(session.sliderState, .suppressed)
        XCTAssertEqual(state.playbackEngine.equalizer.parametricBands, [originalBand])
        state.isABXBlindSessionActive = false

        XCTAssertFalse(session.updateParametricSlider(nextBands: [continuedBand], transaction: txA, isProtected: false, engine: state.playbackEngine.equalizer))
        XCTAssertEqual(state.playbackEngine.equalizer.parametricBands, [originalBand])

        var commitCount = 0
        XCTAssertFalse(session.endParametricSlider(finalBands: [continuedBand], transaction: txA, isProtected: false, engine: state.playbackEngine.equalizer) { _ in
            commitCount += 1
        })
        XCTAssertEqual(commitCount, 0)
        XCTAssertEqual(session.sliderState, .idle)

        // 1b. Parametric revision-owned rollback safety (value-collision case via real Auto-EQ routing):
        //     Track A routes to paramBasePreset ([originalBand]) and previews [previewBand].
        //     Track B routes to paramCollisionPreset ([previewBand]) via real `$currentTrack` routing BEFORE cancellation.
        //     Rollback must see configurationVersion advanced and leave Route B's [previewBand] intact (never restore [originalBand])!
        state.preferences.autoEQRouting.genreRules = [
            GenreEQRule(genreName: "Jazz", presetID: paramBasePreset.id, isEnabled: true),
            GenreEQRule(genreName: "Electronic", presetID: paramCollisionPreset.id, isEnabled: true)
        ]
        state.currentTrack = trackA
        state.recomputeAutoEQRouting()
        XCTAssertEqual(state.playbackEngine.equalizer.parametricBands, [originalBand])
        let txParamA = liveTx()
        session.beginParametricSlider(bands: [originalBand], transaction: txParamA, isProtected: false)
        XCTAssertTrue(session.updateParametricSlider(nextBands: [previewBand], transaction: txParamA, isProtected: false, engine: state.playbackEngine.equalizer))
        state.currentTrack = trackB
        state.recomputeAutoEQRouting()
        let txParamB = liveTx()
        session.handleOwnershipChange(newTransaction: txParamB, engine: state.playbackEngine.equalizer) {}
        XCTAssertEqual(session.sliderState, .suppressed)
        XCTAssertEqual(state.playbackEngine.equalizer.parametricBands, [previewBand],
                       "Parametric rollback must check DSP configurationVersion and never overwrite Route B on value collision")
        XCTAssertFalse(session.updateParametricSlider(nextBands: [continuedBand], transaction: txParamB, isProtected: false, engine: state.playbackEngine.equalizer))
        XCTAssertFalse(session.endParametricSlider(finalBands: [continuedBand], transaction: txParamB, isProtected: false, engine: state.playbackEngine.equalizer) { _ in
            commitCount += 1
        })
        XCTAssertEqual(commitCount, 0)
        XCTAssertEqual(session.sliderState, .idle)

        // 2a. Positive preamp/graphic rollback + headphone-profile isolation:
        //     Route A starts at -3.0 dB, previews 0.0 dB; a mid-drag headphoneProfile change bumps global
        //     configurationVersion WITHOUT bumping preampGraphicVersion, then ABX blind lock triggers cancellation ->
        //     rollback MUST still restore -3.0 dB cleanly!
        let customRouteAPreset = EQPreset(
            id: "user-route-a",
            name: "Route A Warm",
            preampDb: -3.0,
            graphicGainsDb: Array(repeating: -3.0, count: 10),
            parametricBands: [],
            isBuiltIn: false
        )
        state.eqPresets.append(customRouteAPreset)
        state.preferences.autoEQRouting.genreRules = [
            GenreEQRule(genreName: "Jazz", presetID: customRouteAPreset.id, isEnabled: true),
            GenreEQRule(genreName: "Electronic", presetID: "flat", isEnabled: true)
        ]
        state.currentTrack = trackA
        state.recomputeAutoEQRouting()
        XCTAssertEqual(state.playbackEngine.equalizer.preampDb, -3.0, accuracy: 1e-6)
        XCTAssertEqual(state.playbackEngine.equalizer.graphicGainsDb[0], -3.0, accuracy: 1e-6)

        let txRouteA = liveTx()
        session.beginPreampOrGraphicDrag(transaction: txRouteA, isProtected: false)
        let zeroGains = Array(repeating: 0.0, count: 10)
        XCTAssertTrue(session.applyPreampOrGraphicEdit(
            preampDb: 0.0,
            graphicGains: zeroGains,
            transaction: txRouteA,
            isProtected: false,
            engine: state.playbackEngine.equalizer,
            debounce: .milliseconds(80),
            currentTransaction: { liveTx() },
            currentProtected: { state.isABXBlindSessionActive },
            commit: { preamp, gains in
                state.commitRoutedEQEdit(preampDb: preamp, graphicGainsDb: gains, parametricBands: [], undoManager: nil)?.id
            }
        ))
        XCTAssertEqual(state.playbackEngine.equalizer.preampDb, 0.0, accuracy: 1e-6)

        // Unrelated headphoneProfile mutation bumps configurationVersion, NOT preampGraphicVersion -> rollback still restores -3 dB!
        state.playbackEngine.equalizer.headphoneProfile = HeadphoneProfile.builtIns.first
        state.isABXBlindSessionActive = true
        session.handleOwnershipChange(newTransaction: liveTx(), engine: state.playbackEngine.equalizer) {}
        XCTAssertEqual(session.preampGraphicDragState, .suppressed)
        XCTAssertEqual(state.playbackEngine.equalizer.preampDb, -3.0, accuracy: 1e-6,
                       "Preamp rollback must restore baseline when preampGraphicVersion still matches despite headphoneProfile change")
        XCTAssertEqual(state.playbackEngine.equalizer.graphicGainsDb[0], -3.0, accuracy: 1e-6)
        state.isABXBlindSessionActive = false
        XCTAssertFalse(session.endPreampOrGraphicDrag(
            preampDb: 0.0,
            graphicGains: zeroGains,
            transaction: txRouteA,
            isProtected: false,
            engine: state.playbackEngine.equalizer
        ) { _, _ in })

        // 2b. Revision-owned rollback safety (value-collision case):
        //     Route A starts at -3.0 dB, previews 0.0 dB; Route B loads built-in Flat (also 0.0 dB!) via real routing
        //     BEFORE cancellation runs. Rollback must see preampGraphicVersion advanced and NOT overwrite B with -3.0 dB!
        session.beginPreampOrGraphicDrag(transaction: txRouteA, isProtected: false)
        XCTAssertTrue(session.applyPreampOrGraphicEdit(
            preampDb: 0.0,
            graphicGains: zeroGains,
            transaction: txRouteA,
            isProtected: false,
            engine: state.playbackEngine.equalizer,
            debounce: .milliseconds(80),
            currentTransaction: { liveTx() },
            currentProtected: { state.isABXBlindSessionActive },
            commit: { preamp, gains in
                state.commitRoutedEQEdit(preampDb: preamp, graphicGainsDb: gains, parametricBands: [], undoManager: nil)?.id
            }
        ))
        XCTAssertEqual(state.playbackEngine.equalizer.preampDb, 0.0, accuracy: 1e-6)

        // Now switch to Track B (Route B loads built-in "flat" -> 0.0 dB, exact same value as A's last preview,
        // but EqualizerDSP.apply(preset:) increments preampGraphicVersion!)
        state.currentTrack = trackB
        state.recomputeAutoEQRouting()
        let txRouteB = liveTx()
        session.handleOwnershipChange(newTransaction: txRouteB, engine: state.playbackEngine.equalizer) {}
        XCTAssertEqual(session.preampGraphicDragState, .suppressed)
        XCTAssertEqual(state.playbackEngine.equalizer.preampDb, 0.0, accuracy: 1e-6,
                       "Rollback must check preampGraphicVersion and NEVER overwrite Route B's 0 dB preset with Route A's -3 dB baseline")
        XCTAssertEqual(state.playbackEngine.equalizer.graphicGainsDb[0], 0.0, accuracy: 1e-6)

        // Continued drag & lift on B are strictly suppressed
        var gainsB = Array(repeating: 0.0, count: 10)
        gainsB[3] = 8.0
        XCTAssertFalse(session.applyPreampOrGraphicEdit(
            preampDb: -4.5,
            graphicGains: gainsB,
            transaction: txRouteB,
            isProtected: false,
            engine: state.playbackEngine.equalizer,
            debounce: .milliseconds(20),
            currentTransaction: { liveTx() },
            currentProtected: { state.isABXBlindSessionActive },
            commit: { preamp, gains in
                state.commitRoutedEQEdit(preampDb: preamp, graphicGainsDb: gains, parametricBands: [], undoManager: nil)?.id
            }
        ))
        XCTAssertFalse(session.endPreampOrGraphicDrag(
            preampDb: -4.5,
            graphicGains: gainsB,
            transaction: txRouteB,
            isProtected: false,
            engine: state.playbackEngine.equalizer
        ) { preamp, gains in
            state.commitRoutedEQEdit(preampDb: preamp, graphicGainsDb: gains, parametricBands: [], undoManager: nil)
        })
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(state.activeEQPreset.id, "flat", "Route B's built-in flat preset must stay untouched")
        XCTAssertEqual(state.playbackEngine.equalizer.preampDb, 0.0, accuracy: 1e-6)

        // 3. Real routed built-in -> custom preset promotion on first debounce MUST rebind ownership (no self-freeze!),
        //    while a subsequent external route change STILL suppresses continued movement and lift on Route B!
        let jazzRule = GenreEQRule(genreName: "Jazz", presetID: "jazz", isEnabled: true)
        let elecRule = GenreEQRule(genreName: "Electronic", presetID: "electronic", isEnabled: true)
        state.preferences.autoEQRouting.genreRules = [jazzRule, elecRule]
        state.currentTrack = trackA
        state.recomputeAutoEQRouting()
        XCTAssertEqual(state.activeEQPreset.id, "jazz")

        let txJazzInitial = liveTx()
        var jazzGains1 = state.playbackEngine.equalizer.graphicGainsDb
        jazzGains1[2] = 4.0
        session.beginPreampOrGraphicDrag(transaction: txJazzInitial, isProtected: false)
        XCTAssertTrue(session.applyPreampOrGraphicEdit(
            preampDb: -1.0,
            graphicGains: jazzGains1,
            transaction: txJazzInitial,
            isProtected: false,
            engine: state.playbackEngine.equalizer,
            debounce: .milliseconds(25),
            currentTransaction: { liveTx() },
            currentProtected: { state.isABXBlindSessionActive },
            commit: { preamp, gains in
                state.commitRoutedEQEdit(preampDb: preamp, graphicGainsDb: gains, parametricBands: [], undoManager: nil)?.id
            }
        ))

        // Wait deterministically for the real first debounce to promote built-in "jazz" -> "custom-genre-<uuid>"
        await eventually { liveTx().presetID.hasPrefix("custom-genre-") }
        let txJazzPromoted = liveTx()
        XCTAssertTrue(txJazzPromoted.presetID.hasPrefix("custom-genre-"), "Real debounce must promote built-in jazz to custom genre preset")
        XCTAssertNotEqual(txJazzPromoted, txJazzInitial)

        // Simulate SwiftUI `.onChange(of: sliderTransactionIdentity)` delivering the promoted transaction
        session.handleOwnershipChange(newTransaction: txJazzPromoted, engine: state.playbackEngine.equalizer) {}
        XCTAssertEqual(session.preampGraphicDragState, .active(transaction: txJazzPromoted),
                       "Own built-in -> custom promotion must rebind ongoing drag instead of suppressing it")

        // Continued drag on the SAME gesture MUST work cleanly after promotion!
        var jazzGains2 = jazzGains1
        jazzGains2[2] = 6.5
        XCTAssertTrue(session.applyPreampOrGraphicEdit(
            preampDb: -1.5,
            graphicGains: jazzGains2,
            transaction: txJazzPromoted,
            isProtected: false,
            engine: state.playbackEngine.equalizer,
            debounce: .milliseconds(80),
            currentTransaction: { liveTx() },
            currentProtected: { state.isABXBlindSessionActive },
            commit: { preamp, gains in
                state.commitRoutedEQEdit(preampDb: preamp, graphicGainsDb: gains, parametricBands: [], undoManager: nil)?.id
            }
        ))
        XCTAssertTrue(session.endPreampOrGraphicDrag(
            preampDb: -1.5,
            graphicGains: jazzGains2,
            transaction: txJazzPromoted,
            isProtected: false,
            engine: state.playbackEngine.equalizer
        ) { preamp, gains in
            state.commitRoutedEQEdit(preampDb: preamp, graphicGainsDb: gains, parametricBands: [], undoManager: nil)
        })
        XCTAssertEqual(state.activeEQPreset.graphicGainsDb[2], 6.5, accuracy: 1e-6)
        XCTAssertEqual(state.activeEQPreset.preampDb, -1.5, accuracy: 1e-6)

        // Now start a second drag on Jazz, wait deterministically until its debounce commits, THEN externally switch
        // to Electronic (Track B): suppression MUST engage and leave Electronic's built-in preset & DSP untouched!
        let txJazzCustom = liveTx()
        var jazzGains3 = jazzGains2
        jazzGains3[2] = 7.5
        session.beginPreampOrGraphicDrag(transaction: txJazzCustom, isProtected: false)
        XCTAssertTrue(session.applyPreampOrGraphicEdit(
            preampDb: -2.0,
            graphicGains: jazzGains3,
            transaction: txJazzCustom,
            isProtected: false,
            engine: state.playbackEngine.equalizer,
            debounce: .milliseconds(25),
            currentTransaction: { liveTx() },
            currentProtected: { state.isABXBlindSessionActive },
            commit: { preamp, gains in
                state.commitRoutedEQEdit(preampDb: preamp, graphicGainsDb: gains, parametricBands: [], undoManager: nil)?.id
            }
        ))
        await eventually { abs(state.activeEQPreset.preampDb - (-2.0)) <= 1e-6 }
        XCTAssertEqual(state.activeEQPreset.preampDb, -2.0, accuracy: 1e-6,
                       "Second drag debounce must have actually committed before external route switch")

        // External track + route change to Electronic while mouse is STILL held down
        state.currentTrack = trackB
        state.recomputeAutoEQRouting()
        let elecInitialPreamp = state.playbackEngine.equalizer.preampDb
        let elecInitialGains = state.playbackEngine.equalizer.graphicGainsDb
        let txElec = liveTx()
        session.handleOwnershipChange(newTransaction: txElec, engine: state.playbackEngine.equalizer) {}
        XCTAssertEqual(session.preampGraphicDragState, .suppressed)

        // Continued drag & lift on Electronic must NOT mutate Electronic's DSP or preset
        XCTAssertFalse(session.applyPreampOrGraphicEdit(
            preampDb: 5.0,
            graphicGains: gainsB,
            transaction: txElec,
            isProtected: false,
            engine: state.playbackEngine.equalizer,
            debounce: .milliseconds(20),
            currentTransaction: { liveTx() },
            currentProtected: { state.isABXBlindSessionActive },
            commit: { preamp, gains in
                state.commitRoutedEQEdit(preampDb: preamp, graphicGainsDb: gains, parametricBands: [], undoManager: nil)?.id
            }
        ))
        XCTAssertFalse(session.endPreampOrGraphicDrag(
            preampDb: 5.0,
            graphicGains: gainsB,
            transaction: txElec,
            isProtected: false,
            engine: state.playbackEngine.equalizer
        ) { preamp, gains in
            state.commitRoutedEQEdit(preampDb: preamp, graphicGainsDb: gains, parametricBands: [], undoManager: nil)
        })
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(state.activeEQPreset.id, "electronic")
        XCTAssertEqual(state.playbackEngine.equalizer.preampDb, elecInitialPreamp, accuracy: 1e-6)
        XCTAssertEqual(state.playbackEngine.equalizer.graphicGainsDb, elecInitialGains)

        // 4. Protected/ABX playback rejects preamp/graphic drag start and engine mutation
        state.isABXBlindSessionActive = true
        let txABX = liveTx()
        session.beginPreampOrGraphicDrag(transaction: txABX, isProtected: true)
        XCTAssertFalse(session.applyPreampOrGraphicEdit(
            preampDb: 4.0,
            graphicGains: gainsB,
            transaction: txABX,
            isProtected: true,
            engine: state.playbackEngine.equalizer,
            debounce: .milliseconds(20),
            currentTransaction: { liveTx() },
            currentProtected: { state.isABXBlindSessionActive },
            commit: { preamp, gains in
                state.commitRoutedEQEdit(preampDb: preamp, graphicGainsDb: gains, parametricBands: [], undoManager: nil)?.id
            }
        ))
        XCTAssertEqual(state.playbackEngine.equalizer.preampDb, elecInitialPreamp, accuracy: 1e-6)
        state.isABXBlindSessionActive = false
    }

    func testH3NilTrackTransitionRetainsPredecessorAndDrainsDecoderABeforeOpeningB() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("WaveKH3Nil-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let state = AppState(appDataDirectory: dir, inMemory: true)
        state.playbackProgress.waitBeforeDecoding = {}

        // Make track A long enough (2.5 s) that decoder A is genuinely in flight when nil + track B arrive
        let wavA = dir.appendingPathComponent("track_A.wav")
        let wavB = dir.appendingPathComponent("track_B.wav")
        try writeTestToneWAV(to: wavA, sampleRate: 48_000, freqHz: 65.0, durationSeconds: 2.5)
        try writeTestToneWAV(to: wavB, sampleRate: 48_000, freqHz: 7_500.0, durationSeconds: 0.4)
        let attrsA = try FileManager.default.attributesOfItem(atPath: wavA.path)
        let attrsB = try FileManager.default.attributesOfItem(atPath: wavB.path)
        let trackA = Track(
            filePath: wavA.path,
            fileSize: (attrsA[.size] as? NSNumber)?.int64Value ?? 0,
            dateModified: (attrsA[.modificationDate] as? Date) ?? Date(),
            format: .wav, sampleRate: 48_000, bitDepth: 16, channels: 2, durationSeconds: 2.5, title: "A"
        )
        let trackB = Track(
            filePath: wavB.path,
            fileSize: (attrsB[.size] as? NSNumber)?.int64Value ?? 0,
            dateModified: (attrsB[.modificationDate] as? Date) ?? Date(),
            format: .wav, sampleRate: 48_000, bitDepth: 16, channels: 2, durationSeconds: 0.4, title: "B"
        )
        try await state.database.upsertTracks([trackA, trackB])

        actor OpenSignal {
            private var opened = false
            private var waiters: [CheckedContinuation<Void, Never>] = []
            func markOpened() {
                opened = true
                let list = waiters
                waiters.removeAll()
                for c in list { c.resume() }
            }
            func waitUntilOpened() async {
                if opened { return }
                await withCheckedContinuation { waiters.append($0) }
            }
        }
        final class TimelineRecorder: @unchecked Sendable {
            private let lock = NSLock()
            private var active = 0
            private var maxActive = 0
            private var events: [String] = []
            func record(starting: Bool, tag: String) {
                lock.withLock {
                    events.append("\(starting ? "open" : "close"):\(tag)")
                    if starting {
                        active += 1
                        maxActive = max(maxActive, active)
                    } else {
                        active = max(0, active - 1)
                    }
                }
            }
            var result: (maxActive: Int, events: [String]) {
                lock.withLock { (maxActive, events) }
            }
        }

        let openSignalA = OpenSignal()
        let recorder = TimelineRecorder()
        WaveformAnalyzer.onDecoderLifecycleForTesting = { starting, path in
            if path == wavA.path {
                recorder.record(starting: starting, tag: "A")
                if starting { Task { await openSignalA.markOpened() } }
            } else if path == wavB.path {
                recorder.record(starting: starting, tag: "B")
            }
        }
        defer { WaveformAnalyzer.onDecoderLifecycleForTesting = nil }

        // Start Track A and wait until decoder A is genuinely open
        state.currentTrack = trackA
        await openSignalA.waitUntilOpened()

        // Transition A -> nil -> B while decoder A is open
        state.currentTrack = nil
        state.currentTrack = trackB
        await state.playbackProgress.waitForActiveAnalysisForTesting()

        let recorded = recorder.result
        XCTAssertEqual(recorded.maxActive, 1, "Decoder B must NEVER overlap decoder A across an intervening nil transition")
        // A song that is set once more while it is read is read again, after the first decoder was closed.
        XCTAssertEqual(Array(recorded.events.prefix(4)), ["open:A", "close:A", "open:B", "close:B"],
                       "Decoder A must close before decoder B opens after A -> nil -> B")
        XCTAssertEqual(state.playbackProgress.spectralTrackID, trackB.id)
    }

    func testM4GenreSlugCollisionsStayIsolatedAndScopedUndoPreservesUnrelatedAdditions() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("WaveKM4Scoped-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let state = AppState(appDataDirectory: dir, inMemory: true)
        let undoManager = UndoManager()
        undoManager.groupsByEvent = false
        state.setManualFallbackEQ(presetID: "flat", enabled: true)

        // 1. Distinct genres whose normalized slugs would both collapse to "r-b": "R&B" vs "R-B"
        let rnbRule = GenreEQRule(genreName: "R&B", presetID: "jazz", isEnabled: true)
        let rDashBRule = GenreEQRule(genreName: "R-B", presetID: "electronic", isEnabled: true)
        state.preferences.autoEQRouting.genreRules = [rnbRule, rDashBRule]

        let rnbBands = [EQBand(frequencyHz: 95, gainDb: 3.5, q: 1.0, filterType: .lowShelf, isEnabled: true)]
        let rDashBBands = [EQBand(frequencyHz: 4_000, gainDb: -2.5, q: 1.8, filterType: .peaking, isEnabled: true)]

        state.currentTrack = Track(filePath: "/Users/music/rnb.flac", format: .flac, title: "Soul", genres: ["R&B"])
        state.recomputeAutoEQRouting()
        undoManager.beginUndoGrouping()
        let savedRnB = try XCTUnwrap(state.commitRoutedEQEdit(
            preampDb: -1.0, graphicGainsDb: Array(repeating: 0.0, count: 10),
            parametricBands: rnbBands, undoManager: undoManager, actionName: "Edit R&B"
        ))
        undoManager.endUndoGrouping()

        state.currentTrack = Track(filePath: "/Users/music/r-b.flac", format: .flac, title: "Alt", genres: ["R-B"])
        state.recomputeAutoEQRouting()
        undoManager.beginUndoGrouping()
        let savedRDashB = try XCTUnwrap(state.commitRoutedEQEdit(
            preampDb: -0.5, graphicGainsDb: Array(repeating: 0.0, count: 10),
            parametricBands: rDashBBands, undoManager: undoManager, actionName: "Edit R-B"
        ))
        undoManager.endUndoGrouping()

        XCTAssertTrue(savedRnB.id.hasPrefix("custom-genre-"), "R&B must resolve to a UUID-backed genre custom preset")
        XCTAssertTrue(savedRDashB.id.hasPrefix("custom-genre-"), "R-B must resolve to a UUID-backed genre custom preset")
        XCTAssertNotEqual(savedRnB.id, savedRDashB.id, "UUID-keyed custom preset IDs for R&B and R-B must never collide")
        XCTAssertEqual(state.eqPresets.first(where: { $0.id == savedRnB.id })?.parametricBands, rnbBands,
                       "Editing R-B must not overwrite R&B's custom preset")
        XCTAssertEqual(state.eqPresets.first(where: { $0.id == savedRDashB.id })?.parametricBands, rDashBBands)

        // 2. Add an unrelated preset and unrelated genre rule AFTER the R-B edit; Undo/Redo must preserve both!
        let unrelatedPreset = EQPreset(
            id: "user-late-night",
            name: "Late Night Reference",
            preampDb: -2.0,
            graphicGainsDb: Array(repeating: 0.0, count: 10),
            parametricBands: [EQBand(frequencyHz: 120, gainDb: 1.5, q: 0.8, filterType: .lowShelf)],
            isBuiltIn: false
        )
        state.eqPresets.append(unrelatedPreset)
        let unrelatedRule = GenreEQRule(genreName: "Ambient", presetID: unrelatedPreset.id, isEnabled: true)
        state.preferences.autoEQRouting.genreRules.append(unrelatedRule)

        // Undo the R-B edit ONLY
        undoManager.undo()
        XCTAssertEqual(state.preferences.autoEQRouting.genreRules.first(where: { $0.id == rDashBRule.id })?.presetID, "electronic")
        XCTAssertNil(state.eqPresets.first(where: { $0.id == savedRDashB.id }))
        XCTAssertNotNil(state.eqPresets.first(where: { $0.id == unrelatedPreset.id }), "Scoped Undo must preserve later unrelated presets")
        XCTAssertTrue(state.preferences.autoEQRouting.genreRules.contains(where: { $0.id == unrelatedRule.id }),
                      "Scoped Undo must preserve later unrelated routing rules")
        XCTAssertEqual(state.eqPresets.first(where: { $0.id == savedRnB.id })?.parametricBands, rnbBands,
                       "Scoped Undo of R-B must leave R&B untouched")

        // Redo restores R-B without discarding the unrelated additions
        undoManager.redo()
        XCTAssertEqual(state.preferences.autoEQRouting.genreRules.first(where: { $0.id == rDashBRule.id })?.presetID, savedRDashB.id)
        XCTAssertNotNil(state.eqPresets.first(where: { $0.id == unrelatedPreset.id }))
        XCTAssertTrue(state.preferences.autoEQRouting.genreRules.contains(where: { $0.id == unrelatedRule.id }))
    }

    // MARK: - Helpers

    private func writeTestToneWAV(to url: URL, sampleRate: Int, freqHz: Double, durationSeconds: Double) throws {
        let totalFrames = Int(Double(sampleRate) * durationSeconds)
        let channels = 2
        let dataSize = totalFrames * channels * 2
        var wav = Data(capacity: 44 + dataSize)
        func u32(_ v: UInt32) { var le = v.littleEndian; wav.append(Data(bytes: &le, count: 4)) }
        func u16(_ v: UInt16) { var le = v.littleEndian; wav.append(Data(bytes: &le, count: 2)) }
        wav.append(contentsOf: "RIFF".utf8); u32(UInt32(36 + dataSize)); wav.append(contentsOf: "WAVE".utf8)
        wav.append(contentsOf: "fmt ".utf8); u32(16); u16(1); u16(UInt16(channels))
        u32(UInt32(sampleRate)); u32(UInt32(sampleRate * channels * 2)); u16(UInt16(channels * 2)); u16(16)
        wav.append(contentsOf: "data".utf8); u32(UInt32(dataSize))
        for i in 0..<totalFrames {
            let s = sin(2.0 * Double.pi * freqHz * Double(i) / Double(sampleRate)) * 0.5
            var v = Int16((s * 32_767.0).rounded()).littleEndian
            wav.append(Data(bytes: &v, count: 2)); wav.append(Data(bytes: &v, count: 2))
        }
        try wav.write(to: url, options: .atomic)
    }
}

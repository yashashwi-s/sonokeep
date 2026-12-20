import XCTest
import Foundation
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
        state.playbackProgress.decodeDebounce = .milliseconds(35)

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
        let originalBand = EQBand(frequencyHz: 1_000, gainDb: 0.0, q: 1.0, filterType: .peaking, isEnabled: true)
        state.playbackEngine.equalizer.parametricBands = [originalBand]

        let session = EQConsoleEditSession()
        let trackA = UUID()
        let trackB = UUID()
        func makeTx(trackID: UUID, route: ResolvedAutoEQRoute? = nil, protected: Bool = false) -> EQEditTransactionIdentity {
            EQEditTransactionIdentity(
                trackID: trackID,
                route: route ?? state.activeAutoEQRoute,
                deviceUID: nil,
                sampleRate: 48_000,
                presetID: state.activeEQPreset.id,
                presetRevision: 0,
                protected: protected,
                active: !protected
            )
        }

        // 1. Start slider drag on Track A -> preview +6 dB -> Track B starts with SAME band IDs
        let txA = makeTx(trackID: trackA)
        session.beginParametricSlider(bands: [originalBand], transaction: txA, isProtected: false)
        var previewBand = originalBand
        previewBand.gainDb = 6.0
        XCTAssertTrue(session.updateParametricSlider(nextBands: [previewBand], transaction: txA, isProtected: false, engine: state.playbackEngine.equalizer))
        XCTAssertEqual(state.playbackEngine.equalizer.parametricBands, [previewBand])

        // Ownership changes to Track B (same preset, same band ID!)
        var resynced = false
        session.handleOwnershipChange(engine: state.playbackEngine.equalizer) { resynced = true }
        XCTAssertTrue(resynced)
        XCTAssertEqual(session.sliderState, .suppressed)
        XCTAssertEqual(state.playbackEngine.equalizer.parametricBands, [originalBand], "Interrupted drag must restore original bands")

        // Continued drag events from the same physical gesture MUST be suppressed (never fall through to immediate commit!)
        let txB = makeTx(trackID: trackB)
        var continuedBand = originalBand
        continuedBand.gainDb = 9.0
        XCTAssertFalse(session.updateParametricSlider(nextBands: [continuedBand], transaction: txB, isProtected: false, engine: state.playbackEngine.equalizer))
        XCTAssertEqual(state.playbackEngine.equalizer.parametricBands, [originalBand])

        var commitCount = 0
        XCTAssertFalse(session.endParametricSlider(finalBands: [continuedBand], transaction: txB, isProtected: false, engine: state.playbackEngine.equalizer) { _ in
            commitCount += 1
        })
        XCTAssertEqual(commitCount, 0, "Lift after cancelled drag must NOT commit into Track B")
        XCTAssertEqual(session.sliderState, .idle)

        // 2. Route replacement during 200 ms deferred preamp/graphic persistence cancels pending write
        //    AND suppresses continued preamp/graphic movement + lift on Route B (zero engine write or commit into B!)
        var activeTx = txA
        var deferredCommits = 0
        var gains = Array(repeating: 0.0, count: 10)
        gains[3] = 5.5
        session.beginPreampOrGraphicDrag(transaction: txA, isProtected: false)
        XCTAssertTrue(session.applyPreampOrGraphicEdit(
            preampDb: -2.0,
            graphicGains: gains,
            transaction: txA,
            isProtected: false,
            engine: state.playbackEngine.equalizer,
            debounce: .milliseconds(60),
            currentTransaction: { activeTx },
            currentProtected: { false },
            commit: { _, _ in deferredCommits += 1 }
        ))
        XCTAssertTrue(session.hasPendingDeferredPersist)

        // Route switches to B before the 60 ms timer fires while mouse is still held down
        activeTx = txB
        session.handleOwnershipChange(engine: state.playbackEngine.equalizer) {}
        XCTAssertFalse(session.hasPendingDeferredPersist)
        XCTAssertEqual(session.preampGraphicDragState, .suppressed)
        XCTAssertEqual(state.playbackEngine.equalizer.preampDb, 0.0, accuracy: 1e-6, "Interrupted deferred preamp must restore baseline")
        XCTAssertEqual(state.playbackEngine.equalizer.graphicGainsDb[3], 0.0, accuracy: 1e-6, "Interrupted deferred graphic gain must restore baseline")

        // Continued preamp/graphic movement on Route B from the SAME physical drag MUST be suppressed!
        var gainsB = Array(repeating: 0.0, count: 10)
        gainsB[3] = 8.0
        XCTAssertFalse(session.applyPreampOrGraphicEdit(
            preampDb: -4.5,
            graphicGains: gainsB,
            transaction: txB,
            isProtected: false,
            engine: state.playbackEngine.equalizer,
            debounce: .milliseconds(20),
            currentTransaction: { activeTx },
            currentProtected: { false },
            commit: { _, _ in deferredCommits += 1 }
        ), "Continued preamp/graphic drag after ownership change must be suppressed until lift")
        XCTAssertEqual(state.playbackEngine.equalizer.preampDb, 0.0, accuracy: 1e-6)
        XCTAssertEqual(state.playbackEngine.equalizer.graphicGainsDb[3], 0.0, accuracy: 1e-6)

        // Lifting the mouse on B resets cleanly to .idle without committing into B
        XCTAssertFalse(session.endPreampOrGraphicDrag(
            preampDb: -4.5,
            graphicGains: gainsB,
            transaction: txB,
            isProtected: false,
            engine: state.playbackEngine.equalizer
        ) { _, _ in deferredCommits += 1 })
        XCTAssertEqual(session.preampGraphicDragState, .idle)

        // Wait past debounce timers and verify zero commits occurred on B
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(deferredCommits, 0, "Cancelled preamp/graphic drag must never commit into Route B")

        // 3. Even AFTER an earlier debounce already fired on A, an ownership switch mid-drag still suppresses
        //    continued movement and lift on B!
        activeTx = txA
        var routeACommits = 0
        var routeBCommits = 0
        session.beginPreampOrGraphicDrag(transaction: txA, isProtected: false)
        XCTAssertTrue(session.applyPreampOrGraphicEdit(
            preampDb: -1.5,
            graphicGains: gains,
            transaction: txA,
            isProtected: false,
            engine: state.playbackEngine.equalizer,
            debounce: .milliseconds(25),
            currentTransaction: { activeTx },
            currentProtected: { false },
            commit: { _, _ in
                if activeTx == txA { routeACommits += 1 } else { routeBCommits += 1 }
            }
        ))
        try await Task.sleep(for: .milliseconds(55))
        XCTAssertEqual(routeACommits, 1, "Initial debounce on Route A should fire normally")
        XCTAssertFalse(session.hasPendingDeferredPersist)
        XCTAssertEqual(session.preampGraphicDragState, .active(transaction: txA), "Drag remains owned by A even after debounce fires")

        // Now switch to Route B (which loads B's flat baseline) while mouse is STILL held down
        activeTx = txB
        state.playbackEngine.equalizer.preampDb = 0.0
        state.playbackEngine.equalizer.graphicGainsDb = Array(repeating: 0.0, count: 10)
        session.handleOwnershipChange(engine: state.playbackEngine.equalizer) {}
        XCTAssertEqual(session.preampGraphicDragState, .suppressed)

        // Continued drag and lift on B MUST NOT mutate B's engine or commit into B
        XCTAssertFalse(session.applyPreampOrGraphicEdit(
            preampDb: 6.0,
            graphicGains: gainsB,
            transaction: txB,
            isProtected: false,
            engine: state.playbackEngine.equalizer,
            debounce: .milliseconds(20),
            currentTransaction: { activeTx },
            currentProtected: { false },
            commit: { _, _ in routeBCommits += 1 }
        ))
        XCTAssertEqual(state.playbackEngine.equalizer.preampDb, 0.0, accuracy: 1e-6)
        XCTAssertEqual(state.playbackEngine.equalizer.graphicGainsDb[3], 0.0, accuracy: 1e-6)
        XCTAssertFalse(session.endPreampOrGraphicDrag(
            preampDb: 6.0,
            graphicGains: gainsB,
            transaction: txB,
            isProtected: false,
            engine: state.playbackEngine.equalizer
        ) { _, _ in routeBCommits += 1 })
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(routeBCommits, 0, "Continued drag and lift on B after post-debounce switch must never commit into B")

        // 4. Protected/ABX playback rejects preamp/graphic drag start and engine mutation
        session.beginPreampOrGraphicDrag(transaction: makeTx(trackID: trackB, protected: true), isProtected: true)
        XCTAssertFalse(session.applyPreampOrGraphicEdit(
            preampDb: 4.0,
            graphicGains: gains,
            transaction: makeTx(trackID: trackB, protected: true),
            isProtected: true,
            engine: state.playbackEngine.equalizer,
            debounce: .milliseconds(20),
            currentTransaction: { makeTx(trackID: trackB, protected: true) },
            currentProtected: { true },
            commit: { _, _ in routeBCommits += 1 }
        ))
        XCTAssertEqual(state.playbackEngine.equalizer.preampDb, 0.0, accuracy: 1e-6)
        XCTAssertEqual(routeBCommits, 0)
    }

    func testH3NilTrackTransitionRetainsPredecessorAndDrainsDecoderABeforeOpeningB() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("WaveKH3Nil-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let state = AppState(appDataDirectory: dir, inMemory: true)
        state.playbackProgress.decodeDebounce = .zero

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
        XCTAssertEqual(recorded.events, ["open:A", "close:A", "open:B", "close:B"],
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

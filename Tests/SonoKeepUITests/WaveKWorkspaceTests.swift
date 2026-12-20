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

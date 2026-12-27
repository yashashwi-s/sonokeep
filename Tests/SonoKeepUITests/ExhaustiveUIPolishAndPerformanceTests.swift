import AppKit
import Combine
import SwiftUI
import XCTest
import SonoKeepTestSupport
@testable import SonoKeepCore
@testable import SonoKeepAudio
@testable import SonoKeepUI

@MainActor
final class ExhaustiveUIPolishAndPerformanceTests: XCTestCase {

    // MARK: - Helpers

    private func makeSeededAppState() async throws -> AppState {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("SonoKeepPolish-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }

        let state = AppState(
            appDataDirectory: dir,
            inMemory: true,
            launchOverrides: LaunchOverrides(suppressOnboarding: true)
        )
        await state.ensureBootstrapped()
        addTeardownBlock { [weak state] in
            Task { @MainActor in
                state?.stopNeedleDrop()
                state?.playbackEngine.stop()
                state?.releaseIdleSleepAssertion()
            }
        }

        let tracks: [Track] = [
            Track(
                filePath: "/music/Miles Davis/Kind of Blue/01 So What.flac",
                fileSize: 48_000_000,
                format: .flac,
                sampleRate: 96_000,
                bitDepth: 24,
                durationSeconds: 562.5,
                isLossless: true,
                isHiRes: true,
                replayGainTrackDb: -4.2,
                replayGainTrackPeak: 0.94,
                dynamicRangeDR: 13,
                title: "So What",
                artists: ["Miles Davis"],
                album: "Kind of Blue",
                albumArtists: ["Miles Davis"],
                genres: ["Jazz"],
                trackNumber: 1,
                discNumber: 1,
                year: 1959,
                rating: 100,
                isLoved: true
            ),
            Track(
                filePath: "/music/Miles Davis/Kind of Blue (2013 Remaster)/01 So What.flac",
                fileSize: 52_000_000,
                format: .flac,
                sampleRate: 192_000,
                bitDepth: 24,
                durationSeconds: 563.0,
                isLossless: true,
                isHiRes: true,
                replayGainTrackDb: -6.1,
                replayGainTrackPeak: 0.98,
                dynamicRangeDR: 11,
                title: "So What",
                artists: ["Miles Davis"],
                album: "Kind of Blue (2013 Remaster)",
                albumArtists: ["Miles Davis"],
                genres: ["Jazz"],
                trackNumber: 1,
                discNumber: 1,
                year: 2013,
                rating: 80,
                isLoved: false
            ),
            Track(
                filePath: "/music/Bill Evans/Waltz for Debby/01 My Foolish Heart.wav",
                fileSize: 42_000_000,
                format: .wav,
                sampleRate: 44_100,
                bitDepth: 16,
                durationSeconds: 296.0,
                isLossless: true,
                isHiRes: false,
                replayGainTrackDb: -2.0,
                replayGainTrackPeak: 0.89,
                dynamicRangeDR: 14,
                title: "My Foolish Heart",
                artists: ["Bill Evans Trio"],
                album: "Waltz for Debby",
                albumArtists: ["Bill Evans Trio"],
                genres: ["Jazz"],
                trackNumber: 1,
                discNumber: 1,
                year: 1961,
                rating: 90,
                isLoved: true
            ),
        ]
        try await state.database.upsertTracks(tracks)
        state.allTracks = tracks
        state.displayedTracks = tracks
        state.tracksByID = Dictionary(uniqueKeysWithValues: tracks.map { ($0.id, $0) })
        state.currentTrack = tracks[0]
        state.selectedTrackIDs = [tracks[0].id]
        state.playbackProgress.currentTimeSeconds = 128.0
        state.playbackProgress.durationSeconds = tracks[0].durationSeconds
        var waveform: [Float] = []
        waveform.reserveCapacity(240)
        for i in 0..<240 {
            waveform.append(Float(0.25 + 0.65 * abs(sin(Double(i) * 0.14))))
        }
        state.playbackProgress.currentWaveform = waveform
        return state
    }

    @discardableResult
    private func layoutHostingView<V: View>(
        _ view: V,
        appState: AppState,
        size: NSSize
    ) -> NSHostingView<AnyView> {
        let palette = SKTokens.palette(
            appearance: appState.studioAppearance,
            dark: true,
            seed: appState.activeArtworkSeed
        )
        let wrapped = AnyView(
            view
                .environmentObject(appState)
                .environment(\.skPalette, palette)
                .environment(\.skTextSize, appState.studioText)
                .environment(\.skRowDensity, appState.studioDensity)
                .environment(\.skArtworkContext, SonoKeepArtworkContext(cache: appState.artworkCache, database: appState.database))
                .environment(\.skArtworkRevision, appState.artworkCacheRevision)
                .frame(width: size.width, height: size.height)
                .background(palette.background)
        )
        let host = NSHostingView(rootView: wrapped)
        host.frame = NSRect(origin: .zero, size: size)
        host.appearance = NSAppearance(named: .darkAqua)
        host.layoutSubtreeIfNeeded()
        return host
    }

    // MARK: - 1. Combinatorial Studio Configuration Matrix & Zero Cross-Panel Corruption

    func testCombinatorialStudioConfigurationMatrixAndZeroAlbumViewModeCorruption() async throws {
        let state = try await makeSeededAppState()

        // Exhaustively resolve SKTokens.Palette across every skin × brightness scheme
        var resolvedCount = 0
        for skin in StudioSkinID.allCases {
            for scheme in StudioColorSchemePreference.allCases {
                let appearance = StudioAppearancePreferences(skin: skin, scheme: scheme)
                let pDark = SKTokens.palette(appearance: appearance, dark: true, seed: nil)
                let pDarkRepeat = SKTokens.palette(appearance: appearance, dark: true, seed: nil)
                let pLight = SKTokens.palette(appearance: appearance, dark: false, seed: nil)
                XCTAssertEqual(pDark, pDarkRepeat, "Memoized SKTokens.Palette must satisfy Equatable identity")
                if scheme == .automatic {
                    XCTAssertNotEqual(pDark, pLight, "Light vs Dark automatic palettes must compare unequal")
                }
                resolvedCount += 1
            }
        }
        XCTAssertEqual(resolvedCount, StudioSkinID.allCases.count * StudioColorSchemePreference.allCases.count)

        // Verify StudioTransportHeight compact height raised to 66 pt for clean top margin
        XCTAssertEqual(StudioTransportHeight.compact.nominalPoints, 66.0, accuracy: 0.01)
        XCTAssertEqual(MainWindowView.transportHeight, 66.0, accuracy: 0.01)

        // Regression for P0 cross-panel viewMode corruption:
        // Viewing .albums and toggling unrelated workspace settings MUST NOT corrupt .allTracks into .albums!
        state.destination = .albums
        XCTAssertEqual(state.studioCenterMode, .albums)
        state.editWorkspace { w in
            w.showStatusBar.toggle()
            w.transportHeight = .studio
            w.albumCoverZoomPoints = 192
        }
        state.navigate(to: .allTracks)
        XCTAssertEqual(state.destination, .allTracks)
        XCTAssertEqual(state.studioCenterMode, .tracks, "Unrelated workspace edits on Albums must NEVER turn All Tracks into Albums grid")

        // Verify navigate(to:) exits Now Playing & Theater cleanly
        state.enterNowPlaying()
        XCTAssertTrue(state.isInNowPlaying)
        state.theaterPresented = true
        state.navigate(to: .eqAndDSP)
        XCTAssertEqual(state.destination, .eqAndDSP)
        XCTAssertFalse(state.isInNowPlaying)
        XCTAssertFalse(state.theaterPresented)

        // Verify showInspector does NOT alias with meters / artwork / trackInfo
        state.editWorkspace { $0.rightPanelSlots = [StudioRightPanelSlot(content: .meters)] }
        XCTAssertFalse(state.showInspector, "Opening Analytical Meters must not falsely mark showInspector = true")
        state.editWorkspace { $0.rightPanelSlots = [StudioRightPanelSlot(content: .artwork)] }
        XCTAssertFalse(state.showInspector, "Opening Artwork panel must not falsely mark showInspector = true")
        state.editWorkspace { $0.rightPanelSlots = [StudioRightPanelSlot(content: .inspector)] }
        XCTAssertTrue(state.showInspector, "Opening Inspector tab must set showInspector = true")

        // Exercise every transport height × placement × seekbar combination without crashes
        for height in StudioTransportHeight.allCases {
            for placement in StudioTransportPlacement.allCases {
                for seekbar in StudioSeekbarStyle.allCases {
                    state.editWorkspace { w in
                        w.transportHeight = height
                        w.transportPlacement = placement
                        w.seekbarStyle = seekbar
                    }
                    XCTAssertEqual(state.studioWorkspace.transportHeight, height)
                    XCTAssertEqual(state.studioWorkspace.transportPlacement, placement)
                    XCTAssertEqual(state.studioWorkspace.seekbarStyle, seekbar)
                }
            }
        }
    }

    // MARK: - 2. Zero 5 Hz AppState.objectWillChange Storm & Fast LUT Parity

    func testZeroAppStateObjectWillChangeOnSteadyPlaybackTicksAndLUTParity() async throws {
        let state = try await makeSeededAppState()

        var appStatePublishes = 0
        var progressPublishes = 0
        let c1 = state.objectWillChange.sink { _ in appStatePublishes += 1 }
        let c2 = state.playbackProgress.objectWillChange.sink { _ in progressPublishes += 1 }
        defer { c1.cancel(); c2.cancel() }

        // Simulate 20 steady playback ticks (4 seconds at 5 Hz)
        for tick in 1...20 {
            let t = 128.0 + Double(tick) * 0.2
            state.playbackProgress.currentTimeSeconds = t
            state.playbackProgress.albumSessionSideRemainingSeconds = max(0, 600.0 - t)
            state.playbackProgress.clippingMetrics = ClippingMetrics(
                clippedSampleCount: 0,
                peakLinear: Float(0.35 + Double(tick) * 0.01),
                suggestedAttenuationDb: 0.0,
                isClipped: false
            )
        }

        XCTAssertEqual(
            appStatePublishes,
            0,
            "Steady 5 Hz playback ticks MUST emit 0 AppState.objectWillChange broadcasts (isolated to PlaybackProgressState)"
        )
        XCTAssertGreaterThan(progressPublishes, 0)

        // Verify memoized selectedTracks returns exact result cleanly
        let sel1 = state.selectedTracks
        let sel2 = state.selectedTracks
        XCTAssertEqual(sel1.map(\.id), sel2.map(\.id))
        XCTAssertEqual(sel1.count, 1)

        // Verify ArtworkEdgeInk fast 256-entry LUT stays under budget
        let pixels = [UInt8](repeating: 245, count: 48 * 48 * 4)
        let start = CFAbsoluteTimeGetCurrent()
        var lastResult: ArtworkEdgeInkResult?
        for _ in 0..<25 {
            lastResult = ArtworkEdgeInk.sample(
                rgbaPixels: pixels,
                width: 48,
                height: 48,
                canvasRGB: StudioSRGB(r: 250, g: 247, b: 242),
                matteRGB: nil
            )
        }
        let elapsedMs = (CFAbsoluteTimeGetCurrent() - start) * 1000.0
        XCTAssertNotNil(lastResult)
        XCTAssertTrue(lastResult?.anyEdgeNeedsRule ?? false, "Light cover on light canvas should need hairline rule")
        XCTAssertLessThan(elapsedMs, timeLimit(250), "25 edge-ink evaluations with 256-entry LUT must stay fast (took \(elapsedMs) ms)")

        // Verify SpectralWaveformLayout batch inkColors matches per-column inkColor
        let peaks = (0..<128).map { Float(0.2 + 0.7 * abs(sin(Double($0) * 0.1))) }
        let columns = SpectralWaveformLayout.columns(peaks: peaks, rms: peaks, spectralBins: nil, targetColumns: 120)
        let batchColors = SpectralWaveformLayout.inkColors(for: columns, isDark: true, presentation: .monochrome)
        XCTAssertEqual(batchColors.count, columns.count)
        for (col, color) in zip(columns, batchColors) {
            let single = SpectralWaveformLayout.inkColor(for: col.bin, isDark: true, presentation: .monochrome)
            XCTAssertEqual(color, single)
        }
    }

    // MARK: - 3. Interactive State & Regression Invariants (Inspector, Tone Console, Albums)

    func testInspectorSnapshotCommitPreservesLovedAndClearedFieldsAndToneConsolePreservesManualBands() async throws {
        let state = try await makeSeededAppState()
        let track = try XCTUnwrap(state.allTracks.first)

        // 1. InspectorTagsDraftSnapshot preserves isLoved & cleared numeric fields
        let snapshot = InspectorTagsDraftSnapshot(
            heldTracks: [track],
            dirtyFields: ["title", "isLoved", "year", "trackNumber", "discNumber"],
            mixedFields: [],
            addedMultiValues: [:],
            removedMultiValues: [:],
            replacedMultiFields: [],
            title: "So What (Edited)",
            album: "Kind of Blue",
            trackNumber: "",
            trackTotal: "",
            discNumber: "",
            discTotal: "",
            year: "",
            originalYear: "",
            releaseDate: "",
            grouping: "",
            comment: "",
            recordLabel: "",
            catalogNumber: "",
            bpm: "",
            musicalKey: "",
            isCompilation: false,
            isGapless: false,
            artists: ["Miles Davis"],
            albumArtists: ["Miles Davis"],
            genres: ["Jazz"],
            composers: [],
            conductors: [],
            performers: [],
            moods: [],
            work: "",
            movement: "",
            movementNumber: "",
            movementTotal: "",
            orchestra: "",
            sortTitle: "",
            sortArtist: "",
            sortAlbum: "",
            sortAlbumArtist: "",
            sortComposer: "",
            rating: 100,
            isLoved: false,
            customRows: [],
            removedCustomKeys: []
        )
        let payload = try XCTUnwrap(snapshot.buildCommitPayload(tracksByID: state.tracksByID))
        let updated = try XCTUnwrap(payload.tracks.first)
        XCTAssertEqual(updated.title, "So What (Edited)")
        XCTAssertFalse(updated.isLoved, "Snapshot commit MUST preserve isLoved = false")
        XCTAssertNil(updated.year, "Snapshot commit MUST clear year when emptied")
        XCTAssertNil(updated.trackNumber, "Snapshot commit MUST clear trackNumber when emptied")
        XCTAssertNil(updated.discNumber, "Snapshot commit MUST clear discNumber when emptied")

        // 2. Tone Console preserves unrelated manual / EarMatch parametric bands
        let manualBand = EQBand(frequencyHz: 6_400, gainDb: -3.5, q: 6.0, filterType: .peaking, isEnabled: true)
        state.playbackEngine.equalizer.parametricBands = [manualBand]
        state.updateToneConsoleSettings(ToneConsoleSettings(isEnabled: true, subBass: 2.0, air: 1.5))
        state.applyToneConsoleToParametricEQ()
        let afterBands = state.playbackEngine.equalizer.parametricBands
        XCTAssertTrue(
            afterBands.contains(where: { abs($0.frequencyHz - 6_400) < 1.0 && abs($0.gainDb - (-3.5)) < 0.05 }),
            "Applying Tone Console must preserve manual/EarMatch parametric bands"
        )

        // 3. AlbumGridViewModel off-body edition collapsing & hasLoadedOnce
        let vm = AlbumGridViewModel()
        vm.refresh(appState: state, query: AlbumGridQueryState(), debounce: false)
        await eventually { vm.hasLoadedOnce }
        XCTAssertTrue(vm.hasLoadedOnce)
        XCTAssertEqual(vm.displayedAlbums.count, 3)
        vm.setCollapseEditions(true)
        XCTAssertEqual(vm.displayedAlbums.count, 2, "Kind of Blue + 2013 Remaster should collapse to 1 group")
        vm.setCollapseEditions(false)
        XCTAssertEqual(vm.displayedAlbums.count, 3)
    }

    // MARK: - 4. Headless NSHostingView Layout Matrix Across Key Views & Widths

    func testHeadlessNSHostingViewLayoutAcrossKeyViewsWidthsAndCopyCleanliness() async throws {
        let state = try await makeSeededAppState()

        // Verify zero "free for everyone" in CustomisationStudioView source
        let studioSourceURL = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Sources/SonoKeepUI/Studio/CustomisationStudioView.swift")
        XCTAssertTrue(
            FileManager.default.fileExists(atPath: studioSourceURL.path),
            "Missing CustomisationStudioView.swift at \(studioSourceURL.path)"
        )
        let studioSource = try String(contentsOf: studioSourceURL, encoding: .utf8)
        XCTAssertFalse(
            studioSource.localizedCaseInsensitiveContains("free for everyone"),
            "CustomisationStudioView must no longer contain 'free for everyone'"
        )

        // Layout TransportBarView at compact (66pt) and studio (84pt) across narrow (900pt) & wide (1440pt)
        for height in StudioTransportHeight.allCases {
            state.editWorkspace { $0.transportHeight = height }
            for width in [CGFloat(900), CGFloat(1180), CGFloat(1440)] {
                let host = layoutHostingView(
                    TransportBarView(placement: .bottom),
                    appState: state,
                    size: NSSize(width: width, height: height.nominalPoints)
                )
                XCTAssertEqual(host.frame.height, height.nominalPoints, accuracy: 0.5)
                XCTAssertLessThanOrEqual(
                    host.fittingSize.height,
                    height.nominalPoints + 1.0,
                    "TransportBarView must fit within \(height.nominalPoints) pt without crowding top margin at width \(width)"
                )
            }
        }

        // Layout FloatingPlayerView (.standard) and verify it fits inside 304pt content height with zero clip
        state.editDetails { $0.patch.listening = StudioListeningPreferences(miniPlayerStyle: .standard, miniPlayerDock: .floating) }
        let miniHost = layoutHostingView(
            FloatingPlayerView(openLibrary: {}),
            appState: state,
            size: NSSize(width: 280, height: 304)
        )
        XCTAssertLessThanOrEqual(
            miniHost.fittingSize.height,
            308.0,
            "FloatingPlayerView .standard must fit cleanly inside its floating content frame (got \(miniHost.fittingSize.height) pt)"
        )

        // Layout core DSP, Wave N, Studio, Inspector, and Browser surfaces at 900pt and 1280pt
        for width in [CGFloat(900), CGFloat(1280)] {
            _ = layoutHostingView(Wave4DSPLabView(), appState: state, size: NSSize(width: width, height: 820))
            _ = layoutHostingView(NightContourAndClippingPanel(), appState: state, size: NSSize(width: width, height: 640))
            _ = layoutHostingView(EarMatchAndToneConsoleView(), appState: state, size: NSSize(width: width, height: 680))
            _ = layoutHostingView(EQAndDSPView(), appState: state, size: NSSize(width: width, height: 760))
            _ = layoutHostingView(CustomisationStudioView(), appState: state, size: NSSize(width: 312, height: 680))
            _ = layoutHostingView(InspectorDrawerView(), appState: state, size: NSSize(width: 280, height: 640))
            _ = layoutHostingView(MacHomeView(), appState: state, size: NSSize(width: width, height: 760))
            _ = layoutHostingView(AlbumGridView(), appState: state, size: NSSize(width: width, height: 760))
            _ = layoutHostingView(PlayQueueView(), appState: state, size: NSSize(width: width, height: 700))
        }
    }

    // MARK: - 5. Opt-In 2x Retina Visual Inspection Renders (SONOKEEP_RENDER_POLISH_SNAPSHOTS=1)

    func testRenderPolishVisualSnapshotsWhenEnabled() async throws {
        try XCTSkipUnless(
            ProcessInfo.processInfo.environment["SONOKEEP_RENDER_POLISH_SNAPSHOTS"] == "1",
            "Set SONOKEEP_RENDER_POLISH_SNAPSHOTS=1 to export visual verification PNGs."
        )

        let outDir = URL(fileURLWithPath: "/tmp/sonokeep-polish-renders", isDirectory: true)
        try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)

        let state = try await makeSeededAppState()
        state.editDetails {
            $0.patch.appearance = StudioAppearancePreferences(skin: .graphite, scheme: .dark)
        }
        state.editWorkspace {
            $0.transportHeight = .compact
        }

        func savePNG<V: View>(_ view: V, size: NSSize, filename: String) throws {
            let host = layoutHostingView(view, appState: state, size: size)
            let scale: CGFloat = 2.0
            let pxW = Int(size.width * scale)
            let pxH = Int(size.height * scale)
            guard let rep = NSBitmapImageRep(
                bitmapDataPlanes: nil,
                pixelsWide: pxW,
                pixelsHigh: pxH,
                bitsPerSample: 8,
                samplesPerPixel: 4,
                hasAlpha: true,
                isPlanar: false,
                colorSpaceName: .deviceRGB,
                bytesPerRow: 0,
                bitsPerPixel: 0
            ) else {
                XCTFail("Failed to create bitmap rep for \(filename)")
                return
            }
            rep.size = size
            host.cacheDisplay(in: host.bounds, to: rep)
            guard let png = rep.representation(using: .png, properties: [:]) else {
                XCTFail("Failed to encode PNG for \(filename)")
                return
            }
            try png.write(to: outDir.appendingPathComponent(filename))
        }

        try savePNG(
            VStack(spacing: 0) {
                Color.clear
                TransportBarView(placement: .bottom)
            },
            size: NSSize(width: 1120, height: 110),
            filename: "01_transport_bar_compact_66pt.png"
        )

        try savePNG(
            ScrollView {
                VStack(spacing: 16) {
                    Wave4DSPLabView()
                    NightContourAndClippingPanel()
                }
                .padding(16)
            },
            size: NSSize(width: 960, height: 960),
            filename: "02_dsp_lab_progressive_disclosure.png"
        )

        state.editDetails {
            $0.patch.listening = StudioListeningPreferences(miniPlayerStyle: .standard, miniPlayerDock: .floating)
        }
        try savePNG(
            FloatingPlayerView(openLibrary: {}),
            size: NSSize(width: 280, height: 304),
            filename: "03_floating_mini_player_standard.png"
        )

        state.studioTab = .profiles
        try savePNG(
            CustomisationStudioView(),
            size: NSSize(width: 312, height: 520),
            filename: "04_customisation_studio_profiles.png"
        )
    }
}

import AppKit
import AVFoundation
import SonoKeepAudio
import SwiftUI
import XCTest
@testable import SonoKeepCore
@testable import SonoKeepUI

/// Opt-in snapshots for manual review. Uses an isolated library and does not raise windows
/// or change the user's display settings. Set SONOKEEP_REVIEW_DIR to a private test directory.
@MainActor
final class WorkspaceRenderTests: XCTestCase {
    func testRenderWorkspace() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let path = environment["SONOKEEP_REVIEW_DIR"], !path.isEmpty else {
            throw XCTSkip("Set SONOKEEP_REVIEW_DIR for the interactive UI review.")
        }
        let output = URL(fileURLWithPath: path, isDirectory: true)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: scratch) }
        _ = NSApplication.shared
        let state = AppState(appDataDirectory: scratch, inMemory: true)
        state.preferences.hasCompletedOnboarding = true
        let names = Set((environment["SONOKEEP_REVIEW_SCREENS"] ?? "").split(separator: ",").map(String.init))
        func wants(_ name: String) -> Bool { names.isEmpty || names.contains(name) }

        func render<V: View>(_ view: V, _ name: String, _ width: CGFloat, _ height: CGFloat,
                             _ theme: SKThemePreset = .studio, _ accent: SKAccentColor = .system,
                             dark: Bool = false, includeWindowFrame: Bool = false,
                             increaseContrast: Bool = false,
                             toolbarDisplayMode: NSToolbar.DisplayMode? = nil) async throws {
            guard wants(name) else { return }
            state.preferences.themePreset = theme
            state.preferences.accentColor = accent
            state.activeSheet = nil
            state.toast = nil
            let palette = SKTokens.palette(
                appearance: state.studioAppearance,
                dark: dark,
                seed: state.activeArtworkSeed,
                increaseContrast: increaseContrast
            )
            let scheme: ColorScheme = dark ? .dark : .light
            let size = NSSize(width: width, height: height)
            let root = view
                .environmentObject(state)
                .environment(\.skPalette, palette)
                .environment(\.skTextSize, state.preferences.textSize)
                .environment(\.skRowDensity, state.preferences.rowDensity)
                .environment(\.colorScheme, scheme)
                .environment(\.controlActiveState, .key)
                .tint(palette.accentText)
                .frame(width: width, height: height)
            let host = NSHostingView(rootView: root)
            host.frame = NSRect(origin: .zero, size: size)
            let window = NSWindow(contentRect: host.frame, styleMask: [.titled, .closable, .resizable],
                                  backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            let appearanceName: NSAppearance.Name = scheme == .dark
                ? (increaseContrast ? .accessibilityHighContrastDarkAqua : .darkAqua)
                : (increaseContrast ? .accessibilityHighContrastAqua : .aqua)
            window.appearance = NSAppearance(named: appearanceName)
            window.contentView = host
            defer { window.contentView = nil; window.close() }
            window.layoutIfNeeded()
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(250))
            if let mode = toolbarDisplayMode, let toolbar = window.toolbar {
                toolbar.displayMode = mode
                window.layoutIfNeeded()
                host.layoutSubtreeIfNeeded()
                try await Task.sleep(for: .milliseconds(150))
            }
            window.layoutIfNeeded()
            host.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
            let captureView: NSView = includeWindowFrame ? (window.contentView?.superview ?? host) : host
            let bitmap = try XCTUnwrap(captureView.bitmapImageRepForCachingDisplay(in: captureView.bounds))
            captureView.cacheDisplay(in: captureView.bounds, to: bitmap)
            let png = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
            try png.write(to: output.appendingPathComponent(name + ".png"))
            XCTAssertTrue(png.count > 8_000, "\(name) appears empty")
        }

        try await render(OnboardingSheetView(), "onboarding", 630, 510)
        try await render(MainWindowView(), "empty", 1100, 700)
        await state.loadDemoLibrary()
        if let track = state.allTracks.first {
            state.selectedTrackIDs = [track.id]
            state.currentTrack = track
        }
        for pane in SettingsPane.allCases {
            try await render(PreferencesView(initialPane: pane), pane.rawValue, 840, 600)
        }
        try await render(PreferencesView(initialPane: .appearance), "paper", 780, 540, .braunPaper, .vermilion)
        try await render(PreferencesView(initialPane: .appearance), "graphite", 840, 600, .braunGraphite, .forest)
        try await render(PreferencesView(initialPane: .appearance), "mono", 840, 600, .studioMono, .graphite, dark: true)
        state.destination = .allTracks
        state.showColumnBrowser = true
        state.showInspector = true
        try await render(MainWindowView(), "tracks", 1280, 780, .braunPaper, .vermilion)
        state.showColumnBrowser = false
        state.showInspector = false
        try await render(MainWindowView(), "narrow", 920, 600, .braunGraphite, .slateBlue)
        state.destination = .albums
        try await render(MainWindowView(), "albums", 1280, 800, .studio, .forest, dark: true)
        state.destination = .allTracks
        state.studioPresented = true
        try await render(MainWindowView(), "studio_panel", 1440, 900)
        state.studioTab = .layout
        state.studioZone = .right
        state.trySetup(.musicBeePowerDesk, accent: false, size: false)
        try await render(MainWindowView(), "power_desk", 1580, 920)
        state.revertStudioPreview()
        state.studioPresented = false
        state.beginStudioPreview(.init(workspace: .init(viewMode: .albumTracks)))
        try await render(MainWindowView(), "album_tracks", 1280, 800)
        state.revertStudioPreview()
        for skin in [StudioSkinID.obsidian, .vinyl, .cobalt, .graphite] {
            let dark = skin != .vinyl
            state.beginStudioPreview(.init(appearance: .init(skin: skin, scheme: dark ? .dark : .light,
                                                             accentSource: skin.defaultAccentSource)))
            try await render(MainWindowView(), skin == .graphite ? "forest_dark" : skin.rawValue, 1280, 800, dark: dark)
            state.revertStudioPreview()
        }
        state.hasStudioPassEntitlement = true
        let demo = try DemoLibraryGenerator().generate(in: scratch.appendingPathComponent("theater"))
        let jazz = try XCTUnwrap(demo.tracks.first { $0.lyricsSyncedLRC != nil })
        state.currentTrack = jazz
        state.activeOutputDevice = nil
        state.signalPath = SignalPathInfo(sourceSummary: "WAV · 24 bit · 96 kHz", outputSummary: "Stereo · 96 kHz",
            nodes: [.init(stage: "Source", title: "WAV", detail: "24 bit · 96 kHz"),
                    .init(stage: "Decoder", title: "Linear PCM", detail: "Stereo"),
                    .init(stage: "Output", title: "System Output", detail: "96 kHz")])
        // Analyze the real demo file offline. No audio session or physical device is needed.
        let file = try AVAudioFile(forReading: URL(fileURLWithPath: jazz.filePath))
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 2048))
        let tap = AudioTelemetryTap()
        tap.registerObserver()
        defer { tap.unregisterObserver() }
        var frame = AudioTelemetryFrame.silent
        for _ in 0..<24 {
            try file.read(into: buffer)
            let channels = try XCTUnwrap(buffer.floatChannelData)
            tap.pushAudioThread(left: channels[0], right: channels[Int(buffer.format.channelCount) - 1],
                                frameCount: Int(buffer.frameLength), sampleRate: buffer.format.sampleRate, isDoP: false)
            frame = tap.pollFrame(isPlaying: true)
        }
        XCTAssertGreaterThan(frame.leftRMSdBFS, -90)
        state.playbackProgress.currentTimeSeconds = 1.8
        for (stage, name) in [(StudioTheaterStage.albumStage, "theater_album"), (.hifiConsole, "theater_hifi"), (.lyricsCinema, "theater_lyrics")] {
            state.preferences.studioListening = .init(theaterStage: stage)
            try await render(TheaterModeView(capturedFrame: frame), name, 1280, 800, .braunGraphite, .forest, dark: true)
        }
        state.preferences.studioListening = .init(miniPlayerStyle: .compactDeck)
        try await render(FloatingPlayerView(openLibrary: {}), "mini_compact", 320, 224, .braunPaper, .forest)

        // MARK: - Wave 1 Review Renders (13 Required + 4 Supplementary Screens)
        defer { StudioPassManager.shared.setOwnedForTesting(false) }

        // 1. Genuine first-run Songs default baseline (default text Column Browser visible, zero paid chrome)
        state.revertStudioPreview()
        StudioPassManager.shared.setOwnedForTesting(false)
        state.hasStudioPassEntitlement = false
        state.studioPresented = false
        state.destination = .allTracks
        state.showColumnBrowser = true
        state.setRightPanelVisible(false, recordUndo: false)
        state.preferences.studioAppearance = .default
        state.preferences.studioListening = .default
        state.activeLayout.studioExtensions = .default
        try await render(MainWindowView(), "w1_default_baseline", 1280, 780)

        // Enable Studio Pass for licensed Wave 1 showcases
        StudioPassManager.shared.setOwnedForTesting(true)
        state.hasStudioPassEntitlement = true
        state.showColumnBrowser = false
        let demoTracks = state.allTracks

        // 2. Top transport placement + Audiophile metadata template (1280 x 780)
        state.editWorkspace {
            $0 = StudioWorkspaceExtensions(
                transportPlacement: .top,
                transportMetadata: StudioTransportMetadataTemplate(preset: .audiophile)
            )
        }
        try await render(MainWindowView(), "w1_top_transport", 1280, 780)

        // 3. Top transport at narrow 920 x 600
        try await render(MainWindowView(), "w1_top_narrow", 920, 600)

        // 4. Stacked tabbed right panel slots (1440 x 900)
        state.editWorkspace {
            $0 = StudioWorkspaceExtensions(
                rightPanelSlots: [
                    StudioRightPanelSlot(tabs: [
                        StudioRightPanelTab(content: .trackInfo, source: .selection),
                        StudioRightPanelTab(content: .artwork, source: .playing),
                        StudioRightPanelTab(content: .liveLyrics, source: .playing)
                    ]),
                    StudioRightPanelSlot(tabs: [
                        StudioRightPanelTab(content: .upNext, source: .playing),
                        StudioRightPanelTab(content: .inspector, source: .selection)
                    ])
                ],
                rightPanelSplitFraction: 0.46
            )
        }
        try await render(MainWindowView(), "w1_stacked_tabs", 1440, 900)

        // 5. Layout Arranger with tabbed slots + top transport + status bar (1580 x 920)
        state.studioPresented = true
        state.studioTab = .layout
        state.studioZone = .right
        state.focusedStudioRightSlot = 0
        state.editWorkspace {
            $0.transportPlacement = .top
            $0.showStatusBar = true
        }
        try await render(MainWindowView(), "w1_arranger_tabs", 1580, 920)

        // 6. Transport metadata CUSTOM token editor in Studio Layout -> Transport zone (1440 x 900)
        state.studioZone = .player
        state.editWorkspace {
            $0.transportMetadata = StudioTransportMetadataTemplate(
                preset: .custom,
                line1Tokens: [.title, .year],
                line2Tokens: [.artist, .format, .sampleRate, .dynamicRange]
            )
        }
        try await render(MainWindowView(), "w1_metadata_editor", 1440, 900)

        // 7. Thumbnail browser + A-Z Alphabet Index rail (1280 x 800)
        state.studioPresented = false
        state.showColumnBrowser = true
        state.sortSpec = TrackSortSpec(field: "title", ascending: true)
        state.editWorkspace {
            $0 = StudioWorkspaceExtensions(
                browserPlacement: .top,
                browserFacetKeys: ["genre", "albumArtist", "album"],
                rightPanelSlots: [],
                browserPresentation: .thumbnails,
                thumbnailSize: .medium,
                showAlphabetIndex: true
            )
        }
        try await render(MainWindowView(), "w1_thumbnail_index", 1280, 800)

        // 8. Status bar with multi-selection + active filter (1280 x 780)
        state.showColumnBrowser = false
        state.selectedTrackIDs = Set(demoTracks.prefix(3).map(\.id))
        state.searchQuery = "a"
        state.editWorkspace {
            $0 = StudioWorkspaceExtensions(showStatusBar: true)
        }
        state.refreshStatusBarStats()
        try await Task.sleep(for: .milliseconds(80))
        try await render(MainWindowView(), "w1_status_selection", 1280, 780)
        state.searchQuery = ""
        if let firstTrack = demoTracks.first { state.selectedTrackIDs = [firstTrack.id] }

        // 9. Custom fonts + Parent Theme Overrides in Studio Look tab (1440 x 900)
        state.studioPresented = true
        state.studioTab = .look
        state.studioInitialScrollAnchor = "studio-look-inheritance"
        state.editLook {
            $0 = StudioAppearancePreferences(
                skin: .paper,
                scheme: .light,
                accentSource: .preset(.vermilion),
                customFonts: StudioCustomFonts(
                    headings: StudioFontRoleSpec(familyName: "Georgia", weight: .semibold),
                    body: StudioFontRoleSpec(familyName: "Helvetica Neue", weight: .regular),
                    technical: StudioFontRoleSpec(familyName: "Menlo", weight: .regular)
                ),
                themeOverrides: StudioThemeInheritanceOverrides(
                    light: StudioThemeColorOverrideSet(canvasHex: "#F8F2E4", surfaceHex: "#FFFCF5", sidebarHex: "#EFE6D4")
                )
            )
        }
        state.editWorkspace { $0 = .default }
        try await render(MainWindowView(), "w1_font_inheritance", 1440, 900, .braunPaper, .vermilion)
        state.studioInitialScrollAnchor = nil

        // 10. Locked Studio Pass preview for free user (1280 x 780)
        state.studioPresented = false
        state.editLook { $0 = .default }
        StudioPassManager.shared.setOwnedForTesting(false)
        state.hasStudioPassEntitlement = false
        state.editWorkspace {
            $0.transportPlacement = .top
            $0.showStatusBar = true
            $0.showAlphabetIndex = true
        }
        try await render(MainWindowView(), "w1_locked_preview", 1280, 780)
        state.revertStudioPreview()

        // 11. Docked full-width Mini Player edge strip (1280 x 52)
        StudioPassManager.shared.setOwnedForTesting(true)
        state.hasStudioPassEntitlement = true
        state.preferences.studioListening = StudioListeningPreferences(miniPlayerStyle: .standard, miniPlayerDock: .topEdge)
        try await render(FloatingPlayerView(openLibrary: {}), "w1_docked_mini", 1280, 52, .braunGraphite, .forest, dark: true)

        // 12. Embedded Theater Mode workspace tab (1280 x 800)
        state.preferences.studioListening = StudioListeningPreferences(theaterStage: .albumStage, theaterPresentation: .workspaceTab)
        state.editWorkspace { $0 = .default }
        state.openEmbeddedTheaterTab()
        try await render(MainWindowView(), "w1_embedded_theater", 1280, 800, .braunGraphite, .forest, dark: true)
        state.closeEmbeddedTheater()

        // 13. Minimum-width 920 x 600 window with 4 pinned toolbar quick commands demonstrating REAL native NSToolbar overflow
        state.destination = .allTracks
        state.editWorkspace {
            $0 = StudioWorkspaceExtensions(
                rightPanelSlots: [StudioRightPanelSlot(content: .trackInfo, source: .selection)],
                pinnedToolbarCommands: [.toggleAutoDJ, .toggleEqualizer, .cycleReplayGain, .toggleTheaterMode]
            )
        }
        try await render(MainWindowView(), "w1_toolbar_overflow", 920, 600, includeWindowFrame: true, toolbarDisplayMode: .iconAndLabel)

        // 14. Supplementary: Minimum-width 920 x 600 stacked tabbed right panel
        state.editWorkspace {
            $0 = StudioWorkspaceExtensions(
                rightPanelSlots: [
                    StudioRightPanelSlot(tabs: [
                        StudioRightPanelTab(content: .trackInfo, source: .selection),
                        StudioRightPanelTab(content: .liveLyrics, source: .playing)
                    ]),
                    StudioRightPanelSlot(tabs: [
                        StudioRightPanelTab(content: .upNext, source: .playing),
                        StudioRightPanelTab(content: .inspector, source: .selection)
                    ])
                ],
                rightPanelSplitFraction: 0.48,
                showStatusBar: true
            )
        }
        try await render(MainWindowView(), "w1_narrow_stacked", 920, 600)

        // 15. Supplementary: Large text (SKTextSize.large) workspace + stacked right panel + Status Bar (1440 x 900)
        state.preferences.textSize = .large
        try await render(MainWindowView(), "w1_large_text", 1440, 900)
        state.preferences.textSize = .standard

        // 16. Supplementary: Offline library source + offline tracks with Inspector & Status Bar (1280 x 860)
        state.editWorkspace {
            $0 = StudioWorkspaceExtensions(
                rightPanelSlots: [StudioRightPanelSlot(content: .inspector, source: .selection)],
                showStatusBar: true
            )
        }
        if !state.sources.isEmpty {
            let savedSources = state.sources
            let savedTracks = state.allTracks
            let savedByID = state.tracksByID
            state.sources[0].isOnline = false
            let offlineTracks = savedTracks.map { track -> Track in
                var copy = track
                copy.isOffline = true
                return copy
            }
            state.allTracks = offlineTracks
            state.tracksByID = Dictionary(uniqueKeysWithValues: offlineTracks.map { ($0.id, $0) })
            state.recomputeDisplayedTracks()
            state.refreshStatusBarStats()
            try await Task.sleep(for: .milliseconds(80))
            try await render(MainWindowView(), "w1_offline_library", 1280, 860)
            state.sources = savedSources
            state.allTracks = savedTracks
            state.tracksByID = savedByID
            state.recomputeDisplayedTracks()
            state.refreshStatusBarStats()
        }

        // 17. Supplementary: Monochrome + Increase Contrast + hostile mixed override auto-readability
        state.editWorkspace { $0 = StudioWorkspaceExtensions(showStatusBar: true) }
        state.editLook {
            $0 = StudioAppearancePreferences(
                skin: .mono,
                scheme: .dark,
                accentSource: .ink,
                themeOverrides: StudioThemeInheritanceOverrides(
                    dark: StudioThemeColorOverrideSet(canvasHex: "#FFFFFF", surfaceHex: "#000000", sidebarHex: "#808080")
                )
            )
        }
        try await render(MainWindowView(), "w1_monochrome_contrast", 1280, 780, .studioMono, .graphite, dark: true, increaseContrast: true)

        // 16. Supplementary: Narrow 920 x 600 locked preview with BOTH free + paid changes (Keep Free + Unlock + Revert)
        state.editLook { $0 = .default }
        StudioPassManager.shared.setOwnedForTesting(false)
        state.hasStudioPassEntitlement = false
        state.editWorkspace {
            $0.transportPlacement = .top
            $0.showStatusBar = true
        }
        state.editLook { $0.accentSource = .preset(.vermilion) }
        try await render(MainWindowView(), "w1_mixed_free_paid_narrow", 920, 600)
        state.revertStudioPreview()

        // 17. Supplementary: Empty library with Top Transport + Status Bar
        let emptyScratch = FileManager.default.temporaryDirectory.appendingPathComponent("sk-empty-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: emptyScratch) }
        StudioPassManager.shared.setOwnedForTesting(true)
        let emptyState = AppState(appDataDirectory: emptyScratch, inMemory: true)
        emptyState.preferences.hasCompletedOnboarding = true
        emptyState.hasStudioPassEntitlement = true
        emptyState.editWorkspace {
            $0 = StudioWorkspaceExtensions(transportPlacement: .top, showStatusBar: true)
        }
        emptyState.refreshStatusBarStats()
        if wants("w1_empty_library") {
            let emptyPalette = SKTokens.palette(for: .studio, accent: .system)
            let emptyRoot = MainWindowView()
                .environmentObject(emptyState)
                .environment(\.skPalette, emptyPalette)
                .environment(\.skTextSize, emptyState.preferences.textSize)
                .environment(\.skRowDensity, emptyState.preferences.rowDensity)
                .environment(\.colorScheme, .light)
                .environment(\.controlActiveState, .key)
                .frame(width: 1280, height: 780)
            let emptyHost = NSHostingView(rootView: emptyRoot)
            emptyHost.frame = NSRect(origin: .zero, size: NSSize(width: 1280, height: 780))
            let emptyWin = NSWindow(contentRect: emptyHost.frame, styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
            emptyWin.isReleasedWhenClosed = false
            emptyWin.appearance = NSAppearance(named: .aqua)
            emptyWin.contentView = emptyHost
            defer { emptyWin.contentView = nil; emptyWin.close() }
            emptyWin.layoutIfNeeded()
            emptyHost.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(250))
            emptyWin.displayIfNeeded()
            let bmp = try XCTUnwrap(emptyHost.bitmapImageRepForCachingDisplay(in: emptyHost.bounds))
            emptyHost.cacheDisplay(in: emptyHost.bounds, to: bmp)
            let png = try XCTUnwrap(bmp.representation(using: .png, properties: [:]))
            try png.write(to: output.appendingPathComponent("w1_empty_library.png"))
        }
    }

    func testRenderWave2() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let path = environment["SONOKEEP_REVIEW_DIR"], !path.isEmpty else {
            throw XCTSkip("Set SONOKEEP_REVIEW_DIR for Wave 2 UI review renders.")
        }
        let output = URL(fileURLWithPath: path, isDirectory: true)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("sk-w2-render-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: scratch) }
        _ = NSApplication.shared

        let state = AppState(appDataDirectory: scratch, inMemory: true)
        state.preferences.hasCompletedOnboarding = true
        // Render Wave 2 strictly on the FREE tier (no Studio Pass required)
        StudioPassManager.shared.setOwnedForTesting(false)
        state.hasStudioPassEntitlement = false

        let names = Set((environment["SONOKEEP_REVIEW_SCREENS"] ?? "").split(separator: ",").map(String.init))
        func wants(_ name: String) -> Bool { names.isEmpty || names.contains(name) }

        func render<V: View>(
            _ view: V,
            _ name: String,
            _ width: CGFloat,
            _ height: CGFloat,
            _ theme: SKThemePreset = .studio,
            _ accent: SKAccentColor = .system,
            dark: Bool = false,
            increaseContrast: Bool = false
        ) async throws {
            guard wants(name) else { return }
            state.preferences.themePreset = theme
            state.preferences.accentColor = accent
            state.activeSheet = nil
            state.toast = nil
            let palette = SKTokens.palette(
                appearance: state.studioAppearance,
                dark: dark,
                seed: state.activeArtworkSeed,
                increaseContrast: increaseContrast
            )
            let scheme: ColorScheme = dark ? .dark : .light
            let size = NSSize(width: width, height: height)
            let root = view
                .environmentObject(state)
                .environment(\.skPalette, palette)
                .environment(\.skTextSize, state.preferences.textSize)
                .environment(\.skRowDensity, state.preferences.rowDensity)
                .environment(\.colorScheme, scheme)
                .environment(\.controlActiveState, .key)
                .tint(palette.accentText)
                .frame(width: width, height: height)
            let host = NSHostingView(rootView: root)
            host.frame = NSRect(origin: .zero, size: size)
            let window = NSWindow(contentRect: host.frame, styleMask: [.titled, .closable, .resizable],
                                  backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            let appearanceName: NSAppearance.Name = scheme == .dark
                ? (increaseContrast ? .accessibilityHighContrastDarkAqua : .darkAqua)
                : (increaseContrast ? .accessibilityHighContrastAqua : .aqua)
            window.appearance = NSAppearance(named: appearanceName)
            window.contentView = host
            defer { window.contentView = nil; window.close() }
            window.layoutIfNeeded()
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(250))
            window.layoutIfNeeded()
            host.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
            let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: bitmap)
            let png = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
            try png.write(to: output.appendingPathComponent(name + ".png"))
            XCTAssertTrue(png.count > 4_000, "\(name) appears empty")
        }

        await state.loadDemoLibrary()
        let heroTrack = state.allTracks.first(where: { $0.effectiveDurationSeconds >= 200 })
            ?? state.allTracks.first
        if let heroTrack {
            state.selectedTrackIDs = [heroTrack.id]
            state.currentTrack = heroTrack
            state.playbackStatus = .playing
            state.playbackProgress.durationSeconds = heroTrack.effectiveDurationSeconds
            state.playbackProgress.currentTimeSeconds = min(420.0, heroTrack.effectiveDurationSeconds * 0.375)
            if state.playbackProgress.currentWaveform.isEmpty {
                state.playbackProgress.currentWaveform = (0..<180).map { i in
                    Float(0.25 + 0.65 * abs(sin(Double(i) * 0.14)))
                }
            }
        }

        // 1. Preferences -> Playback (840x600 and 780x540 minimum size)
        state.updatePlaybackGestures {
            $0.doubleClickAction = .playNowKeepQueue
            $0.skipCrossfadeOnConsecutiveAlbumTracks = true
        }
        state.preferences.crossfadeSeconds = 3.0
        try await render(PreferencesView(initialPane: .playback), "w2_playback_preferences", 840, 600)
        try await render(PreferencesView(initialPane: .playback), "w2_playback_preferences_780", 780, 540)

        // 2. Preferences -> Shortcuts (840x600 and 780x540)
        try await render(PreferencesView(initialPane: .shortcuts), "w2_shortcuts_table", 840, 600)
        try await render(PreferencesView(initialPane: .shortcuts), "w2_shortcuts_table_780", 780, 540)

        // 3. Shortcut Conflict Prompt (840x600)
        let conflict = ShortcutConflictPrompt(
            targetCommand: .toggleAutoDJ,
            proposedCombo: ShortcutKeyCombo(keyCode: 2, modifierBits: ShortcutKeyCombo.commandBit),
            proposedScope: .app,
            existingCommand: .addBookmark,
            existingScope: .app
        )
        try await render(ShortcutsSettingsView(initialConflict: conflict), "w2_shortcut_conflict", 840, 600)

        // 4. Half-star rating + Skip in Automation across Table, Inspector & Transport (1280x800)
        if let hero = heroTrack,
           let sibling = state.allTracks.first(where: { $0.id != hero.id && $0.genres.first == hero.genres.first }) ?? state.allTracks.first(where: { $0.id != hero.id }) {
            await state.setTrackRating(trackID: hero.id, rating: 70) // 3½ stars
            await state.setTrackSkippedInAutomation(trackID: hero.id, isSkipped: true)
            await state.setTrackRating(trackID: sibling.id, rating: 90) // 4½ stars
            state.currentTrack = state.tracksByID[hero.id] ?? hero
            state.selectedTrackIDs = [hero.id]
        }
        state.destination = .allTracks
        state.showColumnBrowser = false
        state.showInspector = true
        state.inspectorTab = .tags
        state.applyMetadataPivotFilter(field: .genre, value: heroTrack?.genres.first ?? "Jazz")
        try await render(MainWindowView(), "w2_half_rating_exclusion", 1280, 800)
        state.clearAllMetadataPivotFilters()

        // 5. Continuous Auto-DJ 320pt Rules Popover (populated + empty "No matching tracks")
        state.updateAutoDJRules {
            $0.minRating = 0
            $0.recentlyPlayedHours = 0
            $0.artistSeparation = 1
        }
        state.refreshAutoDJPreview()
        try await Task.sleep(for: .milliseconds(150))
        try await render(AutoDJRulesPopoverView(), "w2_autodj_rules", 320, 520)

        let savedTrackRatings = state.allTracks.map { ($0.id, $0.rating) }
        for t in state.allTracks where t.rating >= 100 {
            await state.setTrackRating(trackID: t.id, rating: 80)
        }
        state.updateAutoDJRules {
            $0.minRating = 100
            $0.recentlyPlayedHours = 24
            $0.artistSeparation = 3
        }
        state.refreshAutoDJPreview()
        try await Task.sleep(for: .milliseconds(150))
        try await render(AutoDJRulesPopoverView(), "w2_autodj_empty", 320, 440)
        for (id, r) in savedTrackRatings {
            await state.setTrackRating(trackID: id, rating: r)
        }
        state.updateAutoDJRules {
            $0.minRating = 0
            $0.recentlyPlayedHours = 0
            $0.artistSeparation = 1
        }

        // 6. Weighted Playlist Mixer inside real MainWindowView Radio workspace (1280x800, showing Seed/Mixer switch + saved mix picker + unavailable source warning)
        let mixDemo = WeightedMixPreset(
            name: "Balanced Discovery Mix",
            sources: [
                WeightedMixSource(kind: .builtInRule(.fiveStarFavorites), weightPercent: 45, isLocked: true),
                WeightedMixSource(kind: .builtInRule(.recentlyAdded), weightPercent: 25),
                WeightedMixSource(kind: .builtInRule(.neverPlayed), weightPercent: 20),
                WeightedMixSource(kind: .manualPlaylist(UUID()), weightPercent: 10)
            ]
        )
        state.preferences.weightedMixPresets = [mixDemo]
        state.openWeightedMixer()
        state.showInspector = false
        try await render(MainWindowView(), "w2_weighted_mixer", 1280, 800)

        // 7. Playback Speed Popover (276x320 active 1.25x + bypassed protected output)
        state.signalPath = SignalPathInfo(badge: .lossless, isExclusiveMode: false, isDoPActive: false)
        state.setPlaybackSpeedRate(1.25)
        try await render(PlaybackSpeedPopoverView(), "w2_speed_popover", 276, 330)

        state.signalPath = SignalPathInfo(badge: .bitPerfect, isExclusiveMode: true, isDoPActive: false)
        try await render(PlaybackSpeedPopoverView(), "w2_speed_bypassed", 276, 390)

        // 8. Crossfade Bypass explanation (840x600 with Bit-Perfect Exclusive Mode active)
        state.preferences.crossfadeSeconds = 4.5
        try await render(PreferencesView(initialPane: .playback), "w2_crossfade_bypass", 840, 600)

        // 9. Track Bookmarks on Waveform + Confirmation Banner + Inspector Details (1280x800)
        state.signalPath = SignalPathInfo(badge: .lossless, isExclusiveMode: false, isDoPActive: false)
        state.setPlaybackSpeedRate(1.25)
        if let track = state.currentTrack {
            let dur = max(210.0, track.effectiveDurationSeconds)
            state.playbackProgress.durationSeconds = dur
            state.playbackProgress.currentTimeSeconds = (dur * 0.375).rounded()
            let b1 = TrackBookmark(trackID: track.id, trackPath: track.filePath, positionSeconds: (dur * 0.17).rounded(), name: "Intro motif")
            let b2 = TrackBookmark(trackID: track.id, trackPath: track.filePath, positionSeconds: (dur * 0.18).rounded(), name: "Theme enters")
            let b3 = TrackBookmark(trackID: track.id, trackPath: track.filePath, positionSeconds: (dur * 0.62).rounded(), name: "Solo break")
            try? await state.database.upsertBookmark(b1)
            try? await state.database.upsertBookmark(b2)
            try? await state.database.upsertBookmark(b3)
            await state.reloadBookmarksCaches()
            state.lastBookmarkConfirmation = b3
        }
        state.destination = .allTracks
        state.showInspector = true
        state.inspectorTab = .details
        try await render(MainWindowView(), "w2_bookmarks_waveform", 1280, 800)

        // 10. Dark + Increase Contrast verification (1280x800)
        try await render(MainWindowView(), "w2_dark_contrast", 1280, 800, .studio, .system, dark: true, increaseContrast: true)

        // 11. Narrow 920x600 workspace verification (speed pill + bookmark markers + Auto-DJ)
        state.showInspector = false
        state.lastBookmarkConfirmation = nil
        try await render(MainWindowView(), "w2_narrow_920", 920, 600)

        // 12. Classic seekbar with bookmark ticks (1280x800)
        state.editWorkspace { $0.seekbarStyle = .classicBar }
        state.showInspector = true
        state.inspectorTab = .details
        try await render(MainWindowView(), "w2_classic_bookmarks", 1280, 800)
        state.editWorkspace { $0.seekbarStyle = .waveformBar }

        // 13. Alternate rating glyphs (hearts with true geometric half-fill across Table, Inspector & Transport, 1280x800)
        let prevPass = state.hasStudioPassEntitlement
        StudioPassManager.shared.setOwnedForTesting(true)
        state.hasStudioPassEntitlement = true
        var appearance = state.preferences.effectiveStudioAppearance
        appearance.ratingGlyph = .hearts
        state.preferences.studioAppearance = appearance
        state.inspectorTab = .tags
        try await render(MainWindowView(), "w2_alt_glyphs", 1280, 800)

        appearance.ratingGlyph = .stars
        state.preferences.studioAppearance = appearance
        StudioPassManager.shared.setOwnedForTesting(prevPass)
        state.hasStudioPassEntitlement = prevPass

        state.lastBookmarkConfirmation = nil
        state.resetPlaybackSpeed()
    }
}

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
                .tint(palette.ink)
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

        try await render(OnboardingSheetView(), "onboarding", 580, 560)
        try await render(OnboardingSheetView(), "onboarding_dark", 580, 560, dark: true)
        try await render(CommandPaletteView(), "palette", 900, 620)
        try await render(MainWindowView(), "empty", 1100, 700)
        await state.loadDemoLibrary()
        if let track = state.allTracks.first {
            state.selectedTrackIDs = [track.id]
            state.currentTrack = track
        }
        state.destination = .home
        try await render(MainWindowView(), "home", 1280, 820)
        try await render(MainWindowView(), "home_dark", 1280, 820, dark: true)
        try await render(MainWindowView(), "toolbar", 1280, 500, includeWindowFrame: true, toolbarDisplayMode: .iconOnly)
        try await render(MainWindowView(), "toolbar_words", 1280, 500, includeWindowFrame: true, toolbarDisplayMode: .iconAndLabel)
        state.studioPresented = true
        try await render(MainWindowView(), "home_customize", 1440, 900, dark: true)
        state.studioPresented = false
        try await render(EQAndDSPView(isPopover: true) {}, "equalizer_popover", 520, 440, dark: true)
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
                .tint(palette.ink)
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

    /// Wave 3 Retina Render Suite (C1-C4, ALL FREE): captures all 11 required blueprint screens
    /// plus Dark + Increase Contrast and 920x600 narrow window checks into `SONOKEEP_RENDER_W3`.
    func testRenderWave3() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let path = environment["SONOKEEP_RENDER_W3"], !path.isEmpty else {
            throw XCTSkip("Set SONOKEEP_RENDER_W3=/path/to/dir to render Wave 3 review screenshots.")
        }
        let output = URL(fileURLWithPath: path, isDirectory: true)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("sk-w3-render-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: scratch) }
        _ = NSApplication.shared

        let state = AppState(appDataDirectory: scratch, inMemory: true)
        state.preferences.hasCompletedOnboarding = true
        // Render Wave 3 strictly on the FREE tier (no Studio Pass required)
        StudioPassManager.shared.setOwnedForTesting(false)
        state.hasStudioPassEntitlement = false

        let names = Set((environment["SONOKEEP_REVIEW_SCREENS"] ?? "").split(separator: ",").map(String.init))
        func wants(_ name: String) -> Bool { names.isEmpty || names.contains(name) }

        func render<V: View>(
            _ view: V,
            _ name: String,
            _ width: CGFloat,
            _ height: CGFloat,
            dark: Bool = false,
            increaseContrast: Bool = false
        ) async throws {
            guard wants(name) else { return }
            state.preferences.themePreset = .studio
            state.preferences.accentColor = .system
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
                .tint(palette.ink)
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
            try await Task.sleep(for: .milliseconds(200))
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
        let heroTrack = Track(
            filePath: "/Users/music/Miles Davis/Kind of Blue/03 Blue in Green.flac",
            format: .flac,
            codecName: "FLAC",
            sampleRate: 96_000,
            bitDepth: 24,
            channels: 2,
            isLossless: true,
            isHiRes: true,
            title: "Blue in Green",
            artists: ["Miles Davis", "Bill Evans"],
            album: "Kind of Blue",
            genres: ["Jazz"]
        )
        state.currentTrack = heroTrack
        state.selectedTrackIDs = [heroTrack.id]

        // Populate realistic Audio Units chain slots & discovered list
        let au1 = AudioUnitComponentDescriptor(componentType: 0x61756678, componentSubType: 0x67657120, componentManufacturer: 0x6170706C, name: "AUNBandEQ", manufacturerName: "Apple", versionString: "1.6", isV3: true, isOutOfProcessCapable: true)
        let au2 = AudioUnitComponentDescriptor(componentType: 0x61756678, componentSubType: 0x6C6D7472, componentManufacturer: 0x6170706C, name: "AUPeakLimiter", manufacturerName: "Apple", versionString: "1.6", isV3: true, isOutOfProcessCapable: true)
        let au3 = AudioUnitComponentDescriptor(componentType: 0x61756678, componentSubType: 0x72766232, componentManufacturer: 0x56616C68, name: "ValhallaRoom", manufacturerName: "Valhalla DSP", versionString: "2.0.5", isV3: false, isOutOfProcessCapable: false)
        let auIncompat = AudioUnitComponentDescriptor(componentType: 0x61756F75, componentSubType: 0x64656620, componentManufacturer: 0x4C656761, name: "LegacyMonoOutput", manufacturerName: "Legacy Audio", versionString: "1.0", isV3: false, isOutOfProcessCapable: false, isCompatible: false, incompatibilityReason: "Only stereo effect Audio Units (aufx/aumf) can be inserted in the playback chain.")
        state.availableAudioUnits = [au1, au2, au3, auIncompat]

        let slot1 = AudioUnitChainSlot(descriptor: au1, isBypassed: false, wetPercent: 100, latencySamples: 128, latencySeconds: 0.0029, status: .active)
        let slot2 = AudioUnitChainSlot(descriptor: au3, isBypassed: false, wetPercent: 35, latencySamples: 512, latencySeconds: 0.0116, status: .active)
        let slot3 = AudioUnitChainSlot(descriptor: au2, isBypassed: true, wetPercent: 100, latencySamples: 64, latencySeconds: 0.0014, status: .bypassed)
        state.audioUnitSlots = [slot1, slot2, slot3]
        state.audioUnitMasterBypass = false

        // Configure Auto-EQ routing rules so pill & routing view are realistic
        let usbDAC = AudioDeviceInfo(deviceID: 42, uid: "usb-dac-reference", name: "RME ADI-2 DAC", transportType: .usb, nominalSampleRate: 96_000, supportedSampleRates: [44_100, 96_000], supportsHogMode: true, isDefault: true)
        let speakers = AudioDeviceInfo(deviceID: 43, uid: "studio-monitors", name: "Studio Monitors", transportType: .builtIn, nominalSampleRate: 48_000, supportedSampleRates: [48_000], supportsHogMode: false, isDefault: false)
        state.outputDevices = [usbDAC, speakers]
        state.activeOutputDevice = usbDAC
        state.setManualFallbackEQ(presetID: "flat", enabled: true)
        state.setDeviceEQRule(deviceUID: usbDAC.uid, deviceName: usbDAC.name, action: .deferToGenre)
        state.setDeviceEQRule(deviceUID: speakers.uid, deviceName: speakers.name, action: .disableEQ)
        let warmPresetID = state.eqPresets.first(where: { $0.id != "flat" })?.id ?? "flat"
        state.addGenreEQRule(genreName: "Jazz", presetID: warmPresetID)
        state.addGenreEQRule(genreName: "Classical", presetID: "flat")
        state.recomputeAutoEQRouting()

        // 1. w3_au_chain.png (Full Equalizer & Effects -> Audio Units tab)
        state.eqConsoleTab = .audioUnits
        try await render(EQAndDSPView(isPopover: false), "w3_au_chain", 1040, 680)

        // 2. w3_au_picker.png (Audio Unit Picker sheet)
        try await render(AudioUnitPickerSheetView(), "w3_au_picker", 520, 460)

        // 3. w3_au_bypassed.png (driven by REAL AudioPlaybackEngine Exclusive Bit-Perfect state, ZERO preview injection!)
        state.playbackEngine.configureProtectedOutputForTesting(
            device: usbDAC,
            bitPerfectEnabled: true,
            isExclusiveModeActive: true,
            isDoPActive: false
        )
        state.eqConsoleTab = .audioUnits
        try await render(EQAndDSPView(isPopover: false), "w3_au_bypassed", 1040, 620)
        state.playbackEngine.configureProtectedOutputForTesting(
            device: usbDAC,
            bitPerfectEnabled: false,
            isExclusiveModeActive: false,
            isDoPActive: false
        )

        // 4. w3_au_failure.png (Failed plugin isolated with Retry & Remove while healthy slots stay active)
        var failedSlot2 = slot2
        failedSlot2.isBypassed = true
        failedSlot2.status = .failed(reason: "ValhallaRoom returned render error -10863 and was bypassed automatically to protect playback.")
        failedSlot2.failureCount = 1
        state.audioUnitSlots = [slot1, failedSlot2, slot3]
        try await render(EQAndDSPView(isPopover: false), "w3_au_failure", 1040, 680)
        state.audioUnitSlots = [slot1, slot2, slot3]

        // 5. w3_eq_routing.png (Auto-EQ Routing tab)
        state.eqConsoleTab = .routing
        try await render(EQAndDSPView(isPopover: false), "w3_eq_routing", 1040, 740)

        // 6-8. C3 Raw Tag Inspector (Read-Only, Edit Mode with staged diffs, Review Changes Confirmation Sheet)
        let sampleFrames: [RawTagInspectorFrame] = [
            RawTagInspectorFrame(container: .vorbisFLAC, containerVersionLabel: "Vorbis Comment", frameIdentifier: "TITLE", meaning: "Track Title", occurrenceIndex: 1, duplicateCount: 1, rawValue: "Blue in Green", encodingLabel: "UTF-8", binaryPayloadByteCount: 19, isEditable: true),
            RawTagInspectorFrame(container: .vorbisFLAC, containerVersionLabel: "Vorbis Comment", frameIdentifier: "ARTIST", meaning: "Artist", occurrenceIndex: 1, duplicateCount: 2, rawValue: "Miles Davis", encodingLabel: "UTF-8", binaryPayloadByteCount: 18, isEditable: true),
            RawTagInspectorFrame(container: .vorbisFLAC, containerVersionLabel: "Vorbis Comment", frameIdentifier: "ARTIST", meaning: "Artist", occurrenceIndex: 2, duplicateCount: 2, rawValue: "Bill Evans", encodingLabel: "UTF-8", binaryPayloadByteCount: 17, isEditable: true),
            RawTagInspectorFrame(container: .vorbisFLAC, containerVersionLabel: "Vorbis Comment", frameIdentifier: "ALBUM", meaning: "Album", occurrenceIndex: 1, duplicateCount: 1, rawValue: "Kind of Blue", encodingLabel: "UTF-8", binaryPayloadByteCount: 18, isEditable: true),
            RawTagInspectorFrame(container: .vorbisFLAC, containerVersionLabel: "Vorbis Comment", frameIdentifier: "CATALOGNUMBER", meaning: "Catalog Number", occurrenceIndex: 1, duplicateCount: 1, rawValue: "CL 1355", encodingLabel: "UTF-8", binaryPayloadByteCount: 21, isEditable: true),
            RawTagInspectorFrame(container: .vorbisFLAC, containerVersionLabel: "FLAC Metadata Block", frameIdentifier: "PICTURE", meaning: "Embedded Cover Artwork", occurrenceIndex: 1, duplicateCount: 1, rawValue: "image/jpeg (184,320 B)", encodingLabel: "Binary", binaryPayloadByteCount: 184_320, isBinaryOpaque: true, isEditable: false, editRestrictionReason: "Binary artwork blocks are preserved verbatim.")
        ]
        let roReport = RawTagInspectionReport(
            filePath: heroTrack.filePath,
            containerKind: .vorbisFLAC,
            containerSummary: "FLAC Vorbis Comment (libFLAC 1.4.3)",
            frames: sampleFrames.map { var c = $0; c.isEditable = false; return c },
            canEditInSafeMode: false,
            readOnlyReason: "Read-Only Library Mode is active. Enable Safe Tag Writing in Settings to edit raw frames."
        )
        try await render(
            ScrollView { RawTagsWorkbenchView(targetTrack: heroTrack, previewReport: roReport).padding(16) },
            "w3_raw_tags_readonly",
            1040,
            620
        )

        let safeReport = RawTagInspectionReport(
            filePath: heroTrack.filePath,
            containerKind: .vorbisFLAC,
            containerSummary: "FLAC Vorbis Comment (libFLAC 1.4.3)",
            frames: sampleFrames,
            canEditInSafeMode: true,
            readOnlyReason: nil
        )
        let staged: [RawTagStagedChange] = [
            RawTagStagedChange(kind: .modify, frameIdentifier: "ARTIST", occurrenceIndex: 2, beforeValue: "Bill Evans", afterValue: "Bill Evans (Piano)"),
            RawTagStagedChange(kind: .add, frameIdentifier: "REPLAYGAIN_TRACK_GAIN", occurrenceIndex: 1, beforeValue: nil, afterValue: "-4.20 dB")
        ]
        try await render(
            ScrollView { RawTagsWorkbenchView(targetTrack: heroTrack, previewReport: safeReport, previewStagedChanges: staged).padding(16) },
            "w3_raw_tags_edit",
            1040,
            640
        )

        // Evidence Gap #3: Render RawTagReviewChangesSheet backed by a REAL FLAC file on disk with REAL SafeTagWriter pre-flight validation!
        let realTempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("SonoKeepW3Render-\(UUID().uuidString)", isDirectory: true)
            .appendingPathComponent("Miles Davis/Kind of Blue", isDirectory: true)
        try FileManager.default.createDirectory(at: realTempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: realTempDir.deletingLastPathComponent().deletingLastPathComponent()) }
        let realFLACURL = realTempDir.appendingPathComponent("03 Blue in Green.flac")
        var flacBytes = Data("fLaC".utf8)
        var si = Data(repeating: 0, count: 34)
        si[0] = 0x10; si[2] = 0x10; si[10] = 0x0A; si[11] = 0xC4; si[12] = 0x42; si[13] = 0xF0; si[16] = 0xAC; si[17] = 0x44
        flacBytes.append(0x00); flacBytes.append(contentsOf: [0x00, 0x00, 0x22]); flacBytes.append(si)
        // Include real matching Vorbis comments (TITLE, ARTIST #1/#2, ALBUM, CATALOGNUMBER) matching the staged ARTIST (#2) edit!
        func le32(_ v: UInt32) -> Data {
            Data([UInt8(v & 0xFF), UInt8((v >> 8) & 0xFF), UInt8((v >> 16) & 0xFF), UInt8((v >> 24) & 0xFF)])
        }
        var vc = Data()
        let vendorData = Data("libFLAC 1.4.3".utf8)
        vc.append(le32(UInt32(vendorData.count))); vc.append(vendorData)
        let comments = ["TITLE=Blue in Green", "ARTIST=Miles Davis", "ARTIST=Bill Evans", "ALBUM=Kind of Blue", "CATALOGNUMBER=CL 1355"]
        vc.append(le32(UInt32(comments.count)))
        for c in comments {
            let b = Data(c.utf8)
            vc.append(le32(UInt32(b.count))); vc.append(b)
        }
        flacBytes.append(0x84)
        flacBytes.append(UInt8((vc.count >> 16) & 0xFF))
        flacBytes.append(UInt8((vc.count >> 8) & 0xFF))
        flacBytes.append(UInt8(vc.count & 0xFF))
        flacBytes.append(vc)
        flacBytes.append(contentsOf: [0xFF, 0xF8, 0x69, 0x02, 0x00, 0x10, 0x20, 0x30])
        try flacBytes.write(to: realFLACURL, options: .atomic)
        var realConfirmTrack = heroTrack
        realConfirmTrack.filePath = realFLACURL.path
        realConfirmTrack.isOffline = false
        state.preferences.tagWritePolicy = .canWriteTags

        try await render(
            RawTagReviewChangesSheet(
                track: realConfirmTrack,
                containerSummary: safeReport.containerSummary,
                stagedChanges: staged,
                isWriting: false,
                safeTagWriter: state.safeTagWriter,
                policy: .canWriteTags,
                previewValidated: nil,
                onWrite: {}
            ),
            "w3_raw_tag_confirmation",
            540,
            460
        )

        // 9-11. C4 Multi-Library Manager (Normal, Active-Playback Prompt, Recovery Error)
        let libMain = LibraryCatalogEntry(name: "Main Library", directoryPath: "~/Library/Application Support/SonoKeep", trackCount: 14_820, lastOpenedAt: Date())
        let libArchive = LibraryCatalogEntry(name: "Vinyl & Mastering Archive", directoryPath: "~/Music/SonoKeep Archives/Vinyl", trackCount: 3_245, lastOpenedAt: Date().addingTimeInterval(-86_400))
        let libDJ = LibraryCatalogEntry(name: "DJ Crates 2026", directoryPath: "~/Music/SonoKeep Archives/DJ Crates", trackCount: 1_190, lastOpenedAt: Date().addingTimeInterval(-259_200))
        state.libraryCatalog = [libMain, libArchive, libDJ]
        state.activeLibraryEntry = libMain
        state.pendingLibrarySwitchPrecheck = nil
        state.librarySwitchRecoveryError = nil
        try await render(LibraryManagerSheetView(), "w3_library_manager", 560, 480)

        state.pendingLibrarySwitchPrecheck = LibrarySwitchPrecheck(destination: libArchive, isPlaybackActive: true)
        try await render(LibraryManagerSheetView(), "w3_library_switch_playing", 560, 560)
        state.pendingLibrarySwitchPrecheck = LibrarySwitchPrecheck(destination: libArchive, hasUnsavedEdits: true, isPlaybackActive: true)
        try await render(LibraryManagerSheetView(), "w3_library_switch_playing_unsaved", 560, 580)
        state.pendingLibrarySwitchPrecheck = nil

        state.librarySwitchRecoveryError = "Could not open \"Vinyl & Mastering Archive\": database file is locked or unreadable. Stayed on \"Main Library\"."
        try await render(LibraryManagerSheetView(), "w3_library_recovery", 560, 560)
        state.librarySwitchRecoveryError = nil

        // 12, 13 & 14. Dark + Increase Contrast, 920px Narrow Window inside full MainWindowView chrome, and Large Text!
        state.eqConsoleTab = .audioUnits
        try await render(EQAndDSPView(isPopover: false), "w3_dark_contrast", 1040, 680, dark: true, increaseContrast: true)

        state.destination = .eqAndDSP
        state.eqConsoleTab = .routing
        state.showInspector = false
        try await render(MainWindowView(), "w3_narrow_920", 920, 600)

        let prevTextSize = state.preferences.textSize
        state.preferences.textSize = .large
        state.eqConsoleTab = .audioUnits
        try await render(EQAndDSPView(isPopover: false), "w3_large_text", 1040, 680)
        state.preferences.textSize = prevTextSize
    }

    /// Captures real Retina Mac renders of Wave G4 & Wave G5 bespoke customisations for visual QA.
    func testRenderWaveG4AndG5Showcase() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let path = environment["SONOKEEP_G5_RENDER_DIR"], !path.isEmpty else {
            throw XCTSkip("Set SONOKEEP_G5_RENDER_DIR to render Wave G4/G5 visual QA captures.")
        }
        let output = URL(fileURLWithPath: path, isDirectory: true)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("g5-render-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: scratch) }

        _ = NSApplication.shared
        StudioPassManager.shared.setOwnedForTesting(true)
        defer { StudioPassManager.shared.setOwnedForTesting(false) }

        let state = AppState(appDataDirectory: scratch, inMemory: true)
        state.preferences.hasCompletedOnboarding = true
        state.hasStudioPassEntitlement = true
        await state.loadDemoLibrary()

        let demo = try DemoLibraryGenerator().generate(in: scratch.appendingPathComponent("audio"))
        let activeTrack = demo.tracks.first(where: { $0.lyricsSyncedLRC != nil }) ?? state.allTracks.first
        if let activeTrack {
            state.currentTrack = activeTrack
            state.selectedTrackIDs = [activeTrack.id]
            state.playbackProgress.currentTimeSeconds = 18.4
            state.playbackProgress.durationSeconds = max(180, activeTrack.effectiveDurationSeconds)
        }
        state.signalPath = SignalPathInfo(
            sourceSummary: "FLAC · 24-bit · 96 kHz",
            outputSummary: "DAC Direct · 96 kHz",
            nodes: [
                .init(stage: "Source", title: "FLAC", detail: "24-bit · 96 kHz"),
                .init(stage: "Decoder", title: "Lossless PCM", detail: "Bit-Perfect"),
                .init(stage: "Output", title: "Reference DAC", detail: "96 kHz Stereo")
            ]
        )

        // Generate genuine calibrated stereo audio telemetry frame (real 300ms VU + true sample peak + 48 bands)
        let tap = AudioTelemetryTap()
        tap.registerObserver()
        defer { tap.unregisterObserver() }
        let sampleRate = 48_000.0
        let block = 1024
        var left = [Float](repeating: 0, count: block)
        var right = [Float](repeating: 0, count: block)
        var phase = 0.0
        var capturedFrame = AudioTelemetryFrame.silent
        for _ in 0..<20 {
            for i in 0..<block {
                let s1 = Float(sin(phase)) * 0.24
                let s2 = Float(sin(phase * 2.5)) * 0.08
                left[i] = s1 + s2
                right[i] = (s1 * 0.82) + s2 * 1.1
                phase += (2.0 * .pi * 440.0) / sampleRate
            }
            left.withUnsafeBufferPointer { lBuf in
                right.withUnsafeBufferPointer { rBuf in
                    tap.pushAudioThread(left: lBuf.baseAddress!, right: rBuf.baseAddress!, frameCount: block, sampleRate: sampleRate, isDoP: false)
                }
            }
            capturedFrame = tap.pollFrame(isPlaying: true)
        }

        func capture<V: View>(_ view: V, name: String, width: CGFloat, height: CGFloat, dark: Bool) async throws {
            let palette = SKTokens.palette(
                appearance: state.studioAppearance,
                dark: dark,
                seed: state.activeArtworkSeed,
                increaseContrast: false
            )
            let scheme: ColorScheme = dark ? .dark : .light
            let root = view
                .environmentObject(state)
                .environment(\.skPalette, palette)
                .environment(\.skTextSize, state.preferences.textSize)
                .environment(\.skRowDensity, state.preferences.rowDensity)
                .environment(\.colorScheme, scheme)
                .environment(\.controlActiveState, .key)
                .tint(palette.ink)
                .frame(width: width, height: height)
            let host = NSHostingView(rootView: root)
            host.frame = NSRect(origin: .zero, size: NSSize(width: width, height: height))
            let window = NSWindow(contentRect: host.frame, styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            window.contentView = host
            defer { window.contentView = nil; window.close() }
            window.layoutIfNeeded()
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(300))
            window.layoutIfNeeded()
            host.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
            let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: bitmap)
            let png = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
            try png.write(to: output.appendingPathComponent(name + ".png"))
            XCTAssertGreaterThan(png.count, 5_000, "\(name) appears blank")
        }

        // 1. Braun Archive + Living Lookbook Studio open
        state.applyCollection(.braunArchive)
        state.destination = .albums
        state.studioPresented = true
        state.studioTab = .look
        try await capture(MainWindowView(), name: "g5_01_lookbook_braun_archive", width: 1440, height: 900, dark: false)
        state.studioPresented = false

        // 2. Anodized Silver + Jewel Case Albums Grid
        state.applyCollection(.anodizedSilver)
        state.destination = .albums
        try await capture(MainWindowView(), name: "g5_02_anodized_silver_jewel", width: 1360, height: 860, dark: false)

        // 3. After Hours Vinyl + Vinyl Stage Theater
        state.applyCollection(.afterHoursVinyl)
        state.preferences.studioListening = .init(theaterStage: .albumStage)
        try await capture(TheaterModeView(capturedFrame: capturedFrame), name: "g5_03_after_hours_vinyl_stage", width: 1360, height: 840, dark: true)

        // 4. Reference Mastering + Open Reel Stage Theater
        state.applyCollection(.referenceMastering)
        var reelAppearance = state.studioAppearance
        reelAppearance.stageStyle = .reelToReel
        state.preferences.studioAppearance = reelAppearance
        state.preferences.studioListening = .init(theaterStage: .albumStage)
        try await capture(TheaterModeView(capturedFrame: capturedFrame), name: "g5_04_open_reel_stage", width: 1360, height: 840, dark: true)

        // 5. Reference VU Meters (Precision Ivory + Black Laboratory)
        let meterShowcase = VStack(spacing: 24) {
            ReferenceMeterFaces(frame: capturedFrame, face: .precisionIvory, compact: false)
                .padding(20)
                .background(Color(red: 0.96, green: 0.94, blue: 0.90))
                .clipShape(RoundedRectangle(cornerRadius: 8))
            ReferenceMeterFaces(frame: capturedFrame, face: .blackLaboratory, compact: false)
                .padding(20)
                .background(Color(red: 0.08, green: 0.09, blue: 0.10))
                .clipShape(RoundedRectangle(cornerRadius: 8))
        }
        .padding(28)
        .background(Color(red: 0.11, green: 0.12, blue: 0.13))
        try await capture(meterShowcase, name: "g5_05_reference_vu_meters", width: 640, height: 760, dark: true)

        // 6. Reverse Sleeve (Archive Paper ECM Back Cover — single cohesive grouped album)
        let targetAlbum = state.allTracks.first(where: { $0.album.localizedCaseInsensitiveContains("Symphony") })?.album
            ?? state.allTracks.first(where: { !$0.album.isEmpty })?.album
            ?? "Nocturne Sessions"
        let showcaseDurations: [Double] = [924, 648, 972, 1440]
        let albumTracks = state.allTracks
            .filter { $0.album == targetAlbum }
            .sorted { ($0.trackNumber ?? 0) < ($1.trackNumber ?? 0) }
            .enumerated()
            .map { index, track -> Track in
                var copy = track
                if index < showcaseDurations.count {
                    copy.durationSeconds = showcaseDurations[index]
                }
                return copy
            }
        let firstAlbumArtist = albumTracks.first?.albumArtistDisplay ?? "SonoKeep Ensemble"
        let linerDoc = AlbumLinerDocument.build(
            albumTitle: targetAlbum,
            albumArtist: firstAlbumArtist,
            tracks: albumTracks,
            allLibraryTracks: state.allTracks,
            verdictsByTrackID: [:]
        )
        try await capture(ReverseSleeveView(document: linerDoc, treatment: .archivePaper), name: "g5_06_reverse_sleeve_archive_paper", width: 540, height: 780, dark: false)

        // 7. Libretto Lyrics Theater
        state.applyCollection(.braunArchive)
        var librettoAppearance = state.studioAppearance
        librettoAppearance.lyricsTreatment = .libretto
        state.preferences.studioAppearance = librettoAppearance
        state.preferences.studioListening = .init(theaterStage: .lyricsCinema)
        try await capture(TheaterModeView(capturedFrame: capturedFrame), name: "g5_07_libretto_lyrics", width: 1280, height: 800, dark: false)
    }

    /// Captures real Retina Mac renders of Wave H Reference Lab & Physical Cassette Deck UI for visual QA.
    func testRenderWaveHReferenceLabShowcase() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let path = environment["SONOKEEP_H_RENDER_DIR"], !path.isEmpty else {
            throw XCTSkip("Set SONOKEEP_H_RENDER_DIR to render Wave H Reference Lab visual QA captures.")
        }
        let output = URL(fileURLWithPath: path, isDirectory: true)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("h-render-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: scratch) }

        _ = NSApplication.shared
        StudioPassManager.shared.setOwnedForTesting(true)
        defer { StudioPassManager.shared.setOwnedForTesting(false) }

        let state = AppState(appDataDirectory: scratch, inMemory: true)
        state.preferences.hasCompletedOnboarding = true
        state.hasStudioPassEntitlement = true
        await state.loadDemoLibrary()

        // Hi-Res 24-bit / 96 kHz FLAC track -> classifies as Type IV METAL cassette shell
        let baseTrack = state.allTracks.first
        let hiResTrack = Track(
            filePath: baseTrack?.filePath ?? "/Users/music/Bill Evans/Waltz for Debby/02 Waltz for Debby.flac",
            format: .flac,
            codecName: "FLAC",
            sampleRate: 96_000,
            bitDepth: 24,
            channels: 2,
            durationSeconds: 392.0,
            isLossless: true,
            isHiRes: true,
            artworkHash: baseTrack?.artworkHash,
            title: "Waltz for Debby (Take 2)",
            artists: ["Bill Evans Trio"],
            album: "Waltz for Debby",
            genres: ["Jazz"],
            discNumber: 1
        )
        state.currentTrack = hiResTrack
        state.selectedTrackIDs = [hiResTrack.id]
        state.playbackProgress.currentTimeSeconds = 148.0
        state.playbackProgress.durationSeconds = hiResTrack.durationSeconds
        state.signalPath = SignalPathInfo(
            sourceSummary: "FLAC · 24-bit · 96 kHz",
            outputSummary: "DAC Direct · 96 kHz",
            nodes: [
                .init(stage: "Source", title: "FLAC", detail: "24-bit · 96 kHz"),
                .init(stage: "Decoder", title: "Lossless PCM", detail: "Bit-Perfect"),
                .init(stage: "Output", title: "Reference DAC", detail: "96 kHz Stereo")
            ]
        )

        // Feed genuine multi-harmonic stereo audio through AudioTelemetryTap to collect 64 real spectrogram frames + goniometer points
        let tap = AudioTelemetryTap()
        tap.registerObserver()
        defer { tap.unregisterObserver() }
        let sampleRate = 48_000.0
        let block = 1024
        var left = [Float](repeating: 0, count: block)
        var right = [Float](repeating: 0, count: block)
        var phaseL = 0.0
        var phaseR = 0.0
        var latestFrame = AudioTelemetryFrame.silent
        var history = SpectrogramHistoryBuffer(maxFrames: 64, bandCount: 48)

        for frameIdx in 0..<64 {
            let sweep = Double(frameIdx) / 63.0
            let f1 = 180.0 + 340.0 * sin(sweep * .pi)
            let f2 = f1 * 2.5
            let f3 = 1_400.0 + 2_200.0 * sweep
            let f4 = 5_800.0 - 1_800.0 * sweep
            let stereoSpread = 0.35 + 0.25 * sin(sweep * .pi * 2.0)

            for i in 0..<block {
                let tL = phaseL
                let tR = phaseR
                let baseL = Float(sin(tL) * 0.28 + sin(tL * (f2 / f1)) * 0.14 + sin(tL * (f3 / f1)) * 0.09 + sin(tL * (f4 / f1)) * 0.04)
                let baseR = Float(sin(tR + stereoSpread) * 0.24 + sin(tR * (f2 / f1) - 0.55) * 0.15 + sin(tR * (f3 / f1) + 0.9) * 0.10 + sin(tR * (f4 / f1) - 0.4) * 0.05)
                left[i] = baseL
                right[i] = baseR
                let inc = (2.0 * .pi * f1) / sampleRate
                phaseL += inc
                phaseR += inc
            }

            left.withUnsafeBufferPointer { lBuf in
                right.withUnsafeBufferPointer { rBuf in
                    tap.pushAudioThread(left: lBuf.baseAddress!, right: rBuf.baseAddress!, frameCount: block, sampleRate: sampleRate, isDoP: false)
                }
            }
            latestFrame = tap.pollFrame(isPlaying: true)
            history.append(bands: latestFrame.spectrum48)
        }
        XCTAssertEqual(history.count, 64)
        XCTAssertFalse(latestFrame.goniometerPoints.isEmpty)

        func capture<V: View>(_ view: V, name: String, width: CGFloat, height: CGFloat, dark: Bool) async throws {
            let palette = SKTokens.palette(
                appearance: state.studioAppearance,
                dark: dark,
                seed: state.activeArtworkSeed,
                increaseContrast: false
            )
            let scheme: ColorScheme = dark ? .dark : .light
            let root = view
                .environmentObject(state)
                .environment(\.skPalette, palette)
                .environment(\.skTextSize, state.preferences.textSize)
                .environment(\.skRowDensity, state.preferences.rowDensity)
                .environment(\.colorScheme, scheme)
                .environment(\.controlActiveState, .key)
                .tint(palette.ink)
                .frame(width: width, height: height)
            let host = NSHostingView(rootView: root)
            host.frame = NSRect(origin: .zero, size: NSSize(width: width, height: height))
            let window = NSWindow(contentRect: host.frame, styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            window.contentView = host
            defer { window.contentView = nil; window.close() }
            window.layoutIfNeeded()
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(300))
            window.layoutIfNeeded()
            host.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
            let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: bitmap)
            let png = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
            try png.write(to: output.appendingPathComponent(name + ".png"))
            XCTAssertGreaterThan(png.count, 5_000, "\(name) appears blank")
        }

        // 1. Cassette Deck Theater Stage (1360x840 dark, Hi-Res 24/96 -> Type IV Metal shell)
        state.applyCollection(.referenceMastering)
        var deckAppearance = state.studioAppearance
        deckAppearance.stageStyle = .cassetteDeck
        state.preferences.studioAppearance = deckAppearance
        state.preferences.studioListening = .init(theaterStage: .albumStage)
        try await capture(
            TheaterModeView(capturedFrame: latestFrame),
            name: "h_01_cassette_deck_stage",
            width: 1360,
            height: 840,
            dark: true
        )

        // 2. Stereo Goniometer (.phosphorScope) + Reference VU Meters (.sapphireGlass) side-by-side (1080x720 dark)
        let labInstruments = HStack(alignment: .top, spacing: 24) {
            StereoGoniometerPanel(frame: latestFrame, face: .phosphorScope, compact: false)
                .frame(width: 410)
            VStack(spacing: 18) {
                ReferenceMeterFaces(frame: latestFrame, face: .sapphireGlass, compact: false)
                ReferenceMeterFaces(frame: latestFrame, face: .phosphorScope, compact: true)
            }
            .frame(maxWidth: .infinity)
        }
        .padding(28)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
        .background(Color(red: 0.055, green: 0.062, blue: 0.072))
        try await capture(
            labInstruments,
            name: "h_02_stereo_goniometer_and_faces",
            width: 1080,
            height: 720,
            dark: true
        )

        // 3. Rolling Waterfall Spectrogram (960x560 dark, 64 multi-harmonic frames in Free Analytical Monochrome + Studio Pass Thermal Mastering)
        let spectroShowcase = VStack(spacing: 20) {
            WaterfallSpectrogramPanel(
                history: history,
                palette: .analyticalMonochrome,
                hasStudioPass: false,
                compact: false
            )
            WaterfallSpectrogramPanel(
                history: history,
                palette: .thermalMastering,
                hasStudioPass: true,
                compact: false
            )
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(red: 0.065, green: 0.070, blue: 0.078))
        try await capture(
            spectroShowcase,
            name: "h_03_waterfall_spectrogram",
            width: 960,
            height: 560,
            dark: true
        )
    }

    /// Captures real Retina Mac renders of Wave I Broadcast Loudness Lab, Nagra Silver meter face,
    /// TP-7-inspired Machined Jog Disc stage, and Crossfeed Bode curve for visual QA.
    func testRenderWaveIBroadcastLabShowcase() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let path = environment["SONOKEEP_I_RENDER_DIR"], !path.isEmpty else {
            throw XCTSkip("Set SONOKEEP_I_RENDER_DIR to render Wave I Broadcast Lab visual QA captures.")
        }
        let output = URL(fileURLWithPath: path, isDirectory: true)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("i-render-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: scratch) }

        _ = NSApplication.shared
        StudioPassManager.shared.setOwnedForTesting(true)
        defer { StudioPassManager.shared.setOwnedForTesting(false) }

        let state = AppState(appDataDirectory: scratch, inMemory: true)
        state.preferences.hasCompletedOnboarding = true
        state.hasStudioPassEntitlement = true
        await state.loadDemoLibrary()

        let baseTrack = state.allTracks.first
        let hiResTrack = Track(
            filePath: baseTrack?.filePath ?? "/Users/music/Bill Evans/Waltz for Debby/02 Waltz for Debby.flac",
            format: .flac,
            codecName: "FLAC",
            sampleRate: 96_000,
            bitDepth: 24,
            channels: 2,
            durationSeconds: 392.0,
            isLossless: true,
            isHiRes: true,
            artworkHash: baseTrack?.artworkHash,
            title: "Waltz for Debby (Take 2)",
            artists: ["Bill Evans Trio"],
            album: "Waltz for Debby",
            genres: ["Jazz"],
            trackNumber: 2,
            discNumber: 1
        )
        state.currentTrack = hiResTrack
        state.selectedTrackIDs = [hiResTrack.id]
        state.playbackProgress.currentTimeSeconds = 148.4
        state.playbackProgress.durationSeconds = hiResTrack.durationSeconds
        state.signalPath = SignalPathInfo(
            sourceSummary: "FLAC · 24-bit · 96 kHz",
            outputSummary: "DAC Direct · 96 kHz",
            nodes: [
                .init(stage: "Source", title: "FLAC", detail: "24-bit · 96 kHz"),
                .init(stage: "Decoder", title: "Lossless PCM", detail: "Bit-Perfect"),
                .init(stage: "Output", title: "Reference DAC", detail: "96 kHz Stereo")
            ]
        )

        // Feed genuine dynamic multi-harmonic stereo audio through AudioTelemetryTap to collect 64 real LUFS history samples
        let tap = AudioTelemetryTap()
        tap.registerObserver()
        defer { tap.unregisterObserver() }
        let sampleRate = 48_000.0
        let block = 4800 // 100 ms per frame -> 6.4 s real BS.1770-4 window populating M, S, I, LRA & 4x True Peak
        var left = [Float](repeating: 0, count: block)
        var right = [Float](repeating: 0, count: block)
        var phaseL = 0.0
        var phaseR = 0.0
        var latestFrame = AudioTelemetryFrame.silent
        var loudnessHistory = LoudnessHistoryBuffer(maxFrames: 64)

        for frameIdx in 0..<64 {
            let sweep = Double(frameIdx) / 63.0
            // Dynamic musical loudness contour (~ -24 LUFS up to ~ -12 LUFS with realistic crests)
            let envelope = 0.08 + 0.24 * (0.5 + 0.5 * sin(sweep * .pi * 2.5 - 0.6))
            let f1 = 220.0 + 180.0 * sin(sweep * .pi)
            for i in 0..<block {
                let sL = Float(sin(phaseL) * envelope + sin(phaseL * 2.5) * (envelope * 0.35) + sin(phaseL * 5.2) * (envelope * 0.14))
                let sR = Float(sin(phaseR + 0.35) * (envelope * 0.94) + sin(phaseR * 2.5 - 0.4) * (envelope * 0.38) + sin(phaseR * 5.2 + 0.2) * (envelope * 0.12))
                left[i] = max(-0.98, min(0.98, sL))
                right[i] = max(-0.98, min(0.98, sR))
                let inc = (2.0 * .pi * f1) / sampleRate
                phaseL += inc
                phaseR += inc
            }
            left.withUnsafeBufferPointer { lBuf in
                right.withUnsafeBufferPointer { rBuf in
                    tap.pushAudioThread(left: lBuf.baseAddress!, right: rBuf.baseAddress!, frameCount: block, sampleRate: sampleRate, isDoP: false)
                }
            }
            latestFrame = tap.pollFrame(isPlaying: true)
            loudnessHistory.append(
                LoudnessTelemetrySample(
                    momentaryLUFS: latestFrame.momentaryLUFS,
                    shortTermLUFS: latestFrame.shortTermLUFS,
                    truePeakDBTP: max(latestFrame.truePeakLeftDBTP, latestFrame.truePeakRightDBTP)
                )
            )
        }
        XCTAssertEqual(loudnessHistory.count, 64)

        func capture<V: View>(_ view: V, name: String, width: CGFloat, height: CGFloat, dark: Bool) async throws {
            let palette = SKTokens.palette(
                appearance: state.studioAppearance,
                dark: dark,
                seed: state.activeArtworkSeed,
                increaseContrast: false
            )
            let scheme: ColorScheme = dark ? .dark : .light
            let root = view
                .environmentObject(state)
                .environment(\.skPalette, palette)
                .environment(\.skTextSize, state.preferences.textSize)
                .environment(\.skRowDensity, state.preferences.rowDensity)
                .environment(\.colorScheme, scheme)
                .environment(\.controlActiveState, .key)
                .tint(palette.ink)
                .frame(width: width, height: height)
            let host = NSHostingView(rootView: root)
            host.frame = NSRect(origin: .zero, size: NSSize(width: width, height: height))
            let window = NSWindow(contentRect: host.frame, styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            window.contentView = host
            defer { window.contentView = nil; window.close() }
            window.layoutIfNeeded()
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(300))
            window.layoutIfNeeded()
            host.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
            let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: bitmap)
            let png = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
            try png.write(to: output.appendingPathComponent(name + ".png"))
            XCTAssertGreaterThan(png.count, 5_000, "\(name) appears blank")
        }

        // 1. TP-7-Inspired Machined Jog Disc Theater Stage (1360x840 dark, Hi-Res 24/96)
        state.applyCollection(.referenceMastering)
        var jogAppearance = state.studioAppearance
        jogAppearance.stageStyle = .jogDisc
        state.preferences.studioAppearance = jogAppearance
        state.preferences.studioListening = .init(theaterStage: .albumStage)
        try await capture(
            TheaterModeView(capturedFrame: latestFrame),
            name: "i_01_jog_disc_stage",
            width: 1360,
            height: 840,
            dark: true
        )

        // 2. Broadcast Loudness Lab (64 real LUFS samples) + Nagra Silver Reference Meter Face (1100x720 dark)
        let loudnessAndNagra = HStack(alignment: .top, spacing: 24) {
            BroadcastLoudnessPanel(
                frame: latestFrame,
                history: loudnessHistory,
                target: .constant(.replayGain18),
                face: .nagraSilver,
                onResetIntegrated: {},
                compact: false
            )
            .frame(maxWidth: .infinity)

            VStack(spacing: 18) {
                ReferenceMeterFaces(frame: latestFrame, face: .nagraSilver, compact: false)
                StereoGoniometerPanel(frame: latestFrame, face: .nagraSilver, compact: true)
            }
            .frame(width: 470)
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
        .background(Color(red: 0.055, green: 0.060, blue: 0.068))
        try await capture(
            loudnessAndNagra,
            name: "i_02_broadcast_loudness_and_nagra",
            width: 1100,
            height: 720,
            dark: true
        )

        // 3. Crossfeed Bode Frequency Response Curve at Bauer 700 Hz / -4.5 dB (760x420 dark)
        let crossfeedShowcase = VStack(alignment: .leading, spacing: 14) {
            Text("HEADPHONE CROSSFEED · BAUER BS2B (700 Hz / −4.5 dB)")
                .font(.system(size: 11, weight: .semibold, design: .monospaced))
                .foregroundStyle(Color(red: 0.88, green: 0.90, blue: 0.93))
            CrossfeedCurveView(cutoffHz: 700.0, feedLevelDb: -4.5, isEnabled: true)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(red: 0.065, green: 0.070, blue: 0.078))
        try await capture(
            crossfeedShowcase,
            name: "i_03_crossfeed_bode_curve",
            width: 760,
            height: 420,
            dark: true
        )
    }

    /// Captures real Retina Mac renders of Wave K ("The Listening Archive"):
    /// K1 Spectral Waveform + 4× Scrub Loupe, K2 Mastering EQ Deck (Light & Dark),
    /// K3 Record Rack (Light & Dark), and K4 Archive Editions Sheet.
    func testRenderWaveKShowcase() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let path = environment["SONOKEEP_K_RENDER_DIR"], !path.isEmpty else {
            throw XCTSkip("Set SONOKEEP_K_RENDER_DIR to render Wave K visual QA captures.")
        }
        let output = URL(fileURLWithPath: path, isDirectory: true)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("k-render-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: scratch) }

        _ = NSApplication.shared
        StudioPassManager.shared.setOwnedForTesting(true)
        defer { StudioPassManager.shared.setOwnedForTesting(false) }

        let state = AppState(appDataDirectory: scratch, inMemory: true)
        state.preferences.hasCompletedOnboarding = true
        state.hasStudioPassEntitlement = true
        var look = state.studioAppearance
        look.waveformPresentation = .referenceSpectral
        state.preferences.studioAppearance = look
        await state.loadDemoLibrary()

        // Generate real 3-segment PCM (65 Hz bass -> 880 Hz mid -> 7.5 kHz treble) through real SpectralWaveformAccumulator
        // with MEASURED per-bucket peak and true sum-of-squares RMS (never synthetic peak * constant).
        let sr = 48_000.0
        let totalFrames = Int(sr * 3.0)
        let showcaseBuckets = 1_536
        var acc = SpectralWaveformAccumulator(sampleRate: sr, channels: 2, targetBuckets: showcaseBuckets, totalKnownFrames: Int64(totalFrames))
        var pcm = [Float](repeating: 0, count: totalFrames * 2)
        var peaks = [Float](repeating: 0, count: showcaseBuckets)
        var sumSq = [Double](repeating: 0, count: showcaseBuckets)
        var counts = [Int](repeating: 0, count: showcaseBuckets)
        for i in 0..<totalFrames {
            let frac = Double(i) / Double(totalFrames)
            let freq: Double = frac < 0.33 ? 65.0 : (frac < 0.67 ? 880.0 : 7_500.0)
            let env = Float(0.35 + 0.55 * abs(sin(frac * .pi * 9.0)))
            let s = env * Float(sin(2.0 * .pi * freq * Double(i) / sr))
            pcm[i * 2] = s
            pcm[i * 2 + 1] = s
            let b = min(showcaseBuckets - 1, Int(frac * Double(showcaseBuckets)))
            let a = abs(s)
            if a > peaks[b] { peaks[b] = a }
            sumSq[b] += Double(s * s)
            counts[b] += 1
        }
        var rms = [Float](repeating: 0, count: showcaseBuckets)
        for b in 0..<showcaseBuckets where counts[b] > 0 {
            rms[b] = Float(sqrt(sumSq[b] / Double(counts[b])))
        }
        let maxPeak = peaks.max() ?? 1.0
        if maxPeak > 1e-6 {
            for b in 0..<showcaseBuckets {
                peaks[b] /= maxPeak
                rms[b] /= maxPeak
            }
        }
        pcm.withUnsafeBufferPointer { acc.consumeInterleaved($0, frameCount: totalFrames) }
        let spectralBins = acc.finalize()

        func capture<V: View>(_ view: V, name: String, width: CGFloat, height: CGFloat, dark: Bool) async throws {
            let palette = SKTokens.palette(
                appearance: state.studioAppearance,
                dark: dark,
                seed: state.activeArtworkSeed,
                increaseContrast: false
            )
            let scheme: ColorScheme = dark ? .dark : .light
            let root = view
                .environmentObject(state)
                .environment(\.skPalette, palette)
                .environment(\.skTextSize, state.preferences.textSize)
                .environment(\.skRowDensity, state.preferences.rowDensity)
                .environment(\.colorScheme, scheme)
                .environment(\.controlActiveState, .key)
                .tint(palette.ink)
                .frame(width: width, height: height)
            let host = NSHostingView(rootView: root)
            host.frame = NSRect(origin: .zero, size: NSSize(width: width, height: height))
            let window = NSWindow(contentRect: host.frame, styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            window.contentView = host
            defer { window.contentView = nil; window.close() }
            window.layoutIfNeeded()
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(350))
            window.layoutIfNeeded()
            host.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
            let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: bitmap)
            let backingScale = window.backingScaleFactor
            XCTAssertGreaterThanOrEqual(backingScale, 2.0, "\(name) must capture at 2x Retina scale")
            XCTAssertEqual(bitmap.pixelsWide, Int((width * backingScale).rounded()), "\(name) width pixel mismatch")
            XCTAssertEqual(bitmap.pixelsHigh, Int((height * backingScale).rounded()), "\(name) height pixel mismatch")
            let png = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
            try png.write(to: output.appendingPathComponent(name + ".png"))
            XCTAssertGreaterThan(png.count, 5_000, "\(name) appears blank")
        }

        // 1. K1 Spectral Waveform + 4× Scrub Loupe + A-B Loop + Bookmarks (Dark)
        let firstTrack = state.allTracks.first
        let trackID = firstTrack?.id ?? UUID()
        let trackPath = firstTrack?.filePath ?? "/tmp/demo.flac"
        let sampleBookmarks: [TrackBookmark] = [
            TrackBookmark(trackID: trackID, trackPath: trackPath, positionSeconds: 28, name: "Bass Intro"),
            TrackBookmark(trackID: trackID, trackPath: trackPath, positionSeconds: 122, name: "Piano Bridge"),
            TrackBookmark(trackID: trackID, trackPath: trackPath, positionSeconds: 205, name: "Cymbal Coda")
        ]
        let sampleLoop = ABLoopState(pointASeconds: 82, pointBSeconds: 158)

        let spectralShowcase = VStack(alignment: .leading, spacing: 24) {
            Text("SPECTRAL WAVEFORM · 4TH-ORDER LINKWITZ–RILEY (160 Hz / 2.5 kHz)")
                .font(.system(size: 11, weight: .semibold, design: .monospaced))
                .foregroundStyle(WaveKReferencePalette.dark.secondaryInk.color)

            HStack(spacing: 24) {
                SpectralScrubLoupe(
                    peaks: peaks,
                    rms: rms,
                    bins: spectralBins,
                    progress: 0.16,
                    duration: 240,
                    timelineWidth: 1036,
                    printStyle: SpectralWaveformPrint(scale: 2, dark: true, presentation: .referenceSpectral, archivalPreset: nil)
                )
                SpectralScrubLoupe(
                    peaks: peaks,
                    rms: rms,
                    bins: spectralBins,
                    progress: 0.50,
                    duration: 240,
                    timelineWidth: 1036,
                    printStyle: SpectralWaveformPrint(scale: 2, dark: true, presentation: .referenceSpectral, archivalPreset: nil)
                )
                SpectralScrubLoupe(
                    peaks: peaks,
                    rms: rms,
                    bins: spectralBins,
                    progress: 0.84,
                    duration: 240,
                    timelineWidth: 1036,
                    printStyle: SpectralWaveformPrint(scale: 2, dark: true, presentation: .referenceSpectral, archivalPreset: nil)
                )
            }

            WaveformSeekbarView(
                peaks: peaks,
                rms: rms,
                spectralBins: spectralBins,
                presentation: .referenceSpectral,
                archivalPreset: nil,
                style: .waveformBar,
                currentTime: 118,
                duration: 240,
                cueMarkerProgresses: [0.33, 0.67],
                bookmarks: sampleBookmarks,
                abLoop: sampleLoop,
                onSeek: { _ in }
            )
            .frame(height: 36)
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
        .background(WaveKReferencePalette.dark.instrumentPaper.color)

        try await capture(
            spectralShowcase,
            name: "k_01_spectral_waveform_and_loupe_dark",
            width: 1100,
            height: 360,
            dark: true
        )

        // 2 & 3. K2 Hero Mastering EQ Deck (Light & Dark, ACTIVE 5 filters + Headphone correction + real live spectrum + Phase)
        let eqTap = AudioTelemetryTap()
        eqTap.registerObserver()
        defer { eqTap.unregisterObserver() }
        let eqBlock = 2048
        var eqLeft = [Float](repeating: 0, count: eqBlock)
        var eqRight = [Float](repeating: 0, count: eqBlock)
        for i in 0..<eqBlock {
            let t = Double(i) / sr
            let sL = Float(
                sin(2 * .pi * 62 * t) * 0.24 +
                sin(2 * .pi * 165 * t) * 0.20 +
                sin(2 * .pi * 440 * t) * 0.16 +
                sin(2 * .pi * 1_250 * t) * 0.14 +
                sin(2 * .pi * 3_400 * t) * 0.12 +
                sin(2 * .pi * 8_800 * t) * 0.08 +
                sin(2 * .pi * 13_500 * t) * 0.05
            )
            let sR = Float(
                sin(2 * .pi * 62 * t + 0.2) * 0.22 +
                sin(2 * .pi * 165 * t - 0.3) * 0.19 +
                sin(2 * .pi * 440 * t + 0.4) * 0.17 +
                sin(2 * .pi * 1_250 * t - 0.2) * 0.13 +
                sin(2 * .pi * 3_400 * t + 0.5) * 0.11 +
                sin(2 * .pi * 8_800 * t - 0.4) * 0.07 +
                sin(2 * .pi * 13_500 * t + 0.3) * 0.04
            )
            eqLeft[i] = sL
            eqRight[i] = sR
        }
        for _ in 0..<8 {
            eqLeft.withUnsafeBufferPointer { lBuf in
                eqRight.withUnsafeBufferPointer { rBuf in
                    eqTap.pushAudioThread(left: lBuf.baseAddress!, right: rBuf.baseAddress!, frameCount: eqBlock, sampleRate: sr, isDoP: false)
                }
            }
        }
        let eqLiveTelemetry = eqTap.pollFrame(isPlaying: true)
        XCTAssertTrue(eqLiveTelemetry.isAvailable, "EQ showcase telemetry should be available")

        let eqBands: [EQBand] = [
            EQBand(frequencyHz: 38, gainDb: 0.0, q: 0.707, filterType: .highPass, isEnabled: true),
            EQBand(frequencyHz: 115, gainDb: 3.5, q: 0.85, filterType: .lowShelf, isEnabled: true),
            EQBand(frequencyHz: 620, gainDb: -2.8, q: 2.1, filterType: .peaking, isEnabled: true),
            EQBand(frequencyHz: 3_400, gainDb: 4.2, q: 1.4, filterType: .peaking, isEnabled: true),
            EQBand(frequencyHz: 11_500, gainDb: 2.4, q: 0.75, filterType: .highShelf, isEnabled: true)
        ]
        let masteringPreset = EQPreset(
            id: "wavek-mastering-showcase",
            name: "Studio Mastering Reference",
            preampDb: -1.5,
            graphicGainsDb: Array(repeating: 0.0, count: 10),
            parametricBands: eqBands,
            isBuiltIn: false
        )
        state.saveEQPreset(masteringPreset)
        if let firstProfile = HeadphoneProfile.builtIns.first {
            state.preferences.activeHeadphoneProfileID = firstProfile.id
        }
        state.setEQEnabled(true)
        await state.applyPreferencesToEngines()
        let selectedBand = eqBands[3].id

        let eqLight = MasteringEQDeck(
            selected: .constant(selectedBand),
            expanded: .constant(true),
            bands: eqBands,
            revision: 1,
            commit: { _ in },
            initialPhase: false,
            capturedTelemetry: eqLiveTelemetry
        )
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(WaveKReferencePalette.light.instrumentPaper.color)

        try await capture(
            eqLight,
            name: "k_02_mastering_eq_light",
            width: 1120,
            height: 540,
            dark: false
        )

        let eqDark = MasteringEQDeck(
            selected: .constant(selectedBand),
            expanded: .constant(true),
            bands: eqBands,
            revision: 2,
            commit: { _ in },
            initialPhase: true,
            capturedTelemetry: eqLiveTelemetry
        )
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(WaveKReferencePalette.dark.instrumentPaper.color)

        try await capture(
            eqDark,
            name: "k_03_mastering_eq_dark",
            width: 1120,
            height: 620,
            dark: true
        )

        // 4 & 5. K3 Record Rack (Light & Dark) — seed rich curated archival catalog across multiple shelves
        func makeCoverPNG(bg: (CGFloat, CGFloat, CGFloat), accent: (CGFloat, CGFloat, CGFloat), stripe: Bool) -> Data? {
            let size = 240
            guard let ctx = CGContext(
                data: nil,
                width: size,
                height: size,
                bitsPerComponent: 8,
                bytesPerRow: size * 4,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return nil }
            ctx.setFillColor(red: bg.0, green: bg.1, blue: bg.2, alpha: 1)
            ctx.fill(CGRect(x: 0, y: 0, width: size, height: size))
            ctx.setFillColor(red: accent.0, green: accent.1, blue: accent.2, alpha: 1)
            if stripe {
                ctx.fill(CGRect(x: 0, y: 84, width: size, height: 52))
                ctx.fillEllipse(in: CGRect(x: 132, y: 122, width: 78, height: 78))
            } else {
                ctx.fill(CGRect(x: 24, y: 24, width: size - 48, height: size - 48))
                ctx.setFillColor(red: bg.0, green: bg.1, blue: bg.2, alpha: 1)
                ctx.fillEllipse(in: CGRect(x: 64, y: 64, width: 112, height: 112))
            }
            guard let img = ctx.makeImage() else { return nil }
            let rep = NSBitmapImageRep(cgImage: img)
            return rep.representation(using: .png, properties: [:])
        }

        let curatedAlbums: [(artist: String, album: String, year: Int, tracks: Int, hiRes: Bool, lossless: Bool, sr: Int, bd: Int, bg: (CGFloat, CGFloat, CGFloat), fg: (CGFloat, CGFloat, CGFloat))] = [
            ("Bill Evans Trio", "Waltz for Debby", 1961, 10, true, true, 96_000, 24, (0.14, 0.24, 0.36), (0.86, 0.72, 0.44)),
            ("Miles Davis", "Kind of Blue (Mono)", 1959, 6, true, true, 192_000, 24, (0.09, 0.14, 0.24), (0.62, 0.75, 0.88)),
            ("John Coltrane", "A Love Supreme", 1965, 4, true, true, 96_000, 24, (0.12, 0.11, 0.10), (0.86, 0.82, 0.75)),
            ("Ryuichi Sakamoto", "Async", 2017, 14, true, true, 96_000, 24, (0.78, 0.74, 0.67), (0.28, 0.26, 0.24)),
            ("Glenn Gould", "Goldberg Variations (1981)", 1982, 32, true, true, 96_000, 24, (0.22, 0.16, 0.14), (0.82, 0.64, 0.42)),
            ("Keith Jarrett", "The Köln Concert", 1975, 4, false, true, 44_100, 16, (0.88, 0.85, 0.79), (0.18, 0.22, 0.26)),
            ("Nina Simone", "Pastel Blues", 1965, 9, false, true, 44_100, 16, (0.58, 0.22, 0.18), (0.92, 0.84, 0.72)),
            ("Brian Eno", "Ambient 1: Music for Airports", 1978, 4, false, true, 44_100, 16, (0.80, 0.84, 0.82), (0.22, 0.36, 0.34)),
            ("Nils Frahm", "All Melody", 2018, 12, true, true, 96_000, 24, (0.24, 0.34, 0.29), (0.78, 0.68, 0.50)),
            ("Talk Talk", "Spirit of Eden", 1988, 6, true, true, 96_000, 24, (0.48, 0.36, 0.24), (0.88, 0.78, 0.58)),
            ("Boards of Canada", "Music Has the Right to Children", 1998, 18, false, true, 44_100, 16, (0.24, 0.48, 0.52), (0.86, 0.54, 0.32)),
            ("Björk", "Vespertine", 2001, 12, false, true, 44_100, 16, (0.84, 0.86, 0.90), (0.16, 0.20, 0.32)),
            ("坂本龍一", "1996 (Chamber Works)", 1996, 16, true, true, 88_200, 24, (0.64, 0.30, 0.22), (0.94, 0.88, 0.80)),
            ("Joni Mitchell", "Blue", 1971, 10, true, true, 192_000, 24, (0.10, 0.22, 0.44), (0.76, 0.84, 0.94)),
            ("Nick Drake", "Pink Moon", 1972, 11, false, true, 44_100, 16, (0.72, 0.46, 0.38), (0.18, 0.16, 0.22)),
            ("Herbie Hancock", "Maiden Voyage", 1965, 5, true, true, 96_000, 24, (0.16, 0.36, 0.42), (0.88, 0.72, 0.36)),
            ("Arvo Pärt", "Tabula Rasa", 1984, 6, true, true, 96_000, 24, (0.74, 0.72, 0.68), (0.26, 0.28, 0.32)),
            ("Ahmad Jamal", "At the Pershing: But Not for Me", 1958, 8, false, true, 44_100, 16, (0.52, 0.18, 0.24), (0.92, 0.82, 0.62)),
            ("Stereolab", "Dots and Loops", 1997, 10, false, true, 44_100, 16, (0.34, 0.46, 0.26), (0.90, 0.84, 0.38)),
            ("Fela Kuti", "Expensive Shit", 1975, 2, false, false, 44_100, 16, (0.68, 0.38, 0.14), (0.16, 0.14, 0.12)),
            ("Sade", "Love Deluxe", 1992, 9, false, true, 44_100, 16, (0.26, 0.18, 0.28), (0.86, 0.76, 0.70)),
            ("Debussy · Michelangeli", "Images & Children's Corner", 1971, 12, true, true, 96_000, 24, (0.36, 0.42, 0.48), (0.92, 0.88, 0.76)),
            ("Charles Mingus", "The Black Saint and the Sinner Lady", 1963, 4, true, true, 96_000, 24, (0.58, 0.20, 0.14), (0.94, 0.82, 0.52)),
            ("Alice Coltrane", "Journey in Satchidananda", 1971, 5, true, true, 96_000, 24, (0.38, 0.22, 0.42), (0.90, 0.74, 0.44)),
            ("Chet Baker", "Chet Baker Sings", 1954, 14, false, true, 44_100, 16, (0.16, 0.30, 0.44), (0.92, 0.88, 0.82)),
            ("Thelonious Monk", "Brilliant Corners", 1957, 5, true, true, 96_000, 24, (0.76, 0.58, 0.18), (0.14, 0.14, 0.16)),
            ("Pat Metheny", "Bright Size Life", 1976, 8, false, true, 44_100, 16, (0.24, 0.44, 0.38), (0.92, 0.90, 0.84)),
            ("Dave Brubeck Quartet", "Time Out", 1959, 7, true, true, 192_000, 24, (0.78, 0.30, 0.20), (0.12, 0.18, 0.26)),
            ("Wayne Shorter", "Speak No Evil", 1966, 6, true, true, 96_000, 24, (0.18, 0.26, 0.22), (0.86, 0.78, 0.62)),
            ("Pharoah Sanders", "Karma", 1969, 2, true, true, 96_000, 24, (0.72, 0.28, 0.16), (0.96, 0.84, 0.42)),
            ("Hiroshi Yoshimura", "Music for Nine Post Cards", 1982, 9, false, true, 44_100, 16, (0.82, 0.84, 0.80), (0.24, 0.32, 0.28)),
            ("Haruomi Hosono", "Hosono House", 1973, 11, false, true, 44_100, 16, (0.52, 0.38, 0.26), (0.92, 0.86, 0.74)),
            ("Martha Argerich", "Chopin: 24 Préludes", 1977, 24, true, true, 96_000, 24, (0.14, 0.16, 0.22), (0.84, 0.80, 0.72)),
            ("Sviatoslav Richter", "Rachmaninoff Concerto No. 2", 1959, 6, true, true, 96_000, 24, (0.44, 0.18, 0.20), (0.92, 0.86, 0.78)),
            ("Max Richter", "The Blue Notebooks", 2004, 11, true, true, 96_000, 24, (0.16, 0.26, 0.40), (0.78, 0.84, 0.90)),
            ("Olafur Arnalds", "re:member", 2018, 12, true, true, 96_000, 24, (0.68, 0.70, 0.72), (0.18, 0.20, 0.24)),
            ("Cocteau Twins", "Heaven or Las Vegas", 1990, 10, false, true, 44_100, 16, (0.48, 0.24, 0.46), (0.92, 0.72, 0.78)),
            ("Aphex Twin", "Selected Ambient Works 85–92", 1992, 13, false, true, 44_100, 16, (0.86, 0.86, 0.84), (0.14, 0.14, 0.14)),
            ("Massive Attack", "Mezzanine", 1998, 11, false, true, 44_100, 16, (0.14, 0.14, 0.16), (0.84, 0.84, 0.82)),
            ("Portishead", "Dummy", 1994, 11, false, true, 44_100, 16, (0.18, 0.28, 0.34), (0.82, 0.88, 0.92)),
            ("Radiohead", "In Rainbows", 2007, 10, true, true, 48_000, 24, (0.20, 0.14, 0.16), (0.92, 0.56, 0.24)),
            ("Fleetwood Mac", "Rumours (Master)", 1977, 11, true, true, 96_000, 24, (0.84, 0.78, 0.68), (0.28, 0.24, 0.20)),
            ("Steely Dan", "Aja", 1977, 7, true, true, 192_000, 24, (0.12, 0.12, 0.14), (0.84, 0.30, 0.24)),
            ("Dire Straits", "Brothers in Arms", 1985, 9, true, true, 96_000, 24, (0.22, 0.36, 0.52), (0.88, 0.80, 0.64)),
            ("Stan Getz & João Gilberto", "Getz/Gilberto", 1964, 8, true, true, 96_000, 24, (0.84, 0.42, 0.18), (0.94, 0.88, 0.76)),
            ("Caetano Veloso", "Transa", 1972, 7, false, true, 44_100, 16, (0.30, 0.48, 0.28), (0.92, 0.82, 0.34)),
            ("Buena Vista Social Club", "Buena Vista Social Club", 1997, 14, true, true, 96_000, 24, (0.60, 0.44, 0.28), (0.94, 0.88, 0.78)),
            ("Ali Farka Touré", "Talking Timbuktu", 1994, 10, false, true, 44_100, 16, (0.64, 0.32, 0.18), (0.92, 0.82, 0.56)),
            ("Nusrat Fateh Ali Khan", "Mustt Mustt", 1990, 11, false, true, 44_100, 16, (0.56, 0.20, 0.26), (0.90, 0.76, 0.42)),
            ("Ravi Shankar", "Three Ragas", 1956, 3, false, true, 44_100, 16, (0.74, 0.44, 0.16), (0.22, 0.16, 0.14)),
            ("Archival Tape Transfer", "Unlabeled Reel Session (No Cover)", 1968, 6, true, true, 96_000, 24, (0.0, 0.0, 0.0), (0.0, 0.0, 0.0))
        ]
        var extraTracks: [Track] = []
        for (idx, item) in curatedAlbums.enumerated() {
            let isMissingArt = item.album.contains("No Cover")
            let artHash: String? = isMissingArt ? nil : String(format: "wavek_showcase_art_%02d", idx)
            if let artHash, let png = makeCoverPNG(bg: item.bg, accent: item.fg, stripe: idx.isMultiple(of: 2)) {
                try await state.database.saveArtwork(hash: artHash, mimeType: "image/png", width: 240, height: 240, data: png)
                state.artworkCache.store(hash: artHash, data: png)
            }
            for t in 1...item.tracks {
                extraTracks.append(
                    Track(
                        filePath: "/Users/archive/\(item.artist)/\(item.album)/\(String(format: "%02d", t)) Track.flac",
                        format: item.lossless ? .flac : .mp3,
                        codecName: item.lossless ? "FLAC" : "MP3",
                        sampleRate: item.sr,
                        bitDepth: item.bd,
                        channels: 2,
                        durationSeconds: Double(210 + (t * 17) % 180),
                        isLossless: item.lossless,
                        isHiRes: item.hiRes,
                        artworkHash: artHash,
                        title: "Track \(t)",
                        artists: [item.artist],
                        album: item.album,
                        albumArtists: [item.artist],
                        genres: ["Archive"],
                        trackNumber: t,
                        discNumber: 1,
                        year: item.year,
                        playCount: max(1, 30 - idx)
                    )
                )
            }
        }
        try await state.database.upsertTracks(extraTracks)
        await state.reloadTracksFromDatabase()

        let gridModel = AlbumGridViewModel()
        await gridModel.loadNow(appState: state, query: AlbumGridQueryState())
        let cards = gridModel.albums
        let rackSnap = await RecordRackSnapshot.make(
            albums: cards,
            width: 1020,
            sort: .artist,
            alphabet: true
        )
        XCTAssertGreaterThanOrEqual(rackSnap.rows.count, 2, "Wave K Record Rack showcase should exercise multiple shelves")
        let firstAlbumID = cards.first(where: { $0.album == "Waltz for Debby" })?.id ?? cards.first?.id

        var mutableSelectedLight = firstAlbumID
        let rackLight = RecordRackView(
            model: gridModel,
            rack: .constant(rackSnap),
            selectedID: Binding(get: { mutableSelectedLight }, set: { mutableSelectedLight = $0 }),
            sort: .artist,
            select: { mutableSelectedLight = $0.id },
            open: { _ in },
            flip: { _ in }
        )
        .background(WaveKReferencePalette.light.instrumentPaper.color)

        try await capture(
            rackLight,
            name: "k_04_record_rack_light",
            width: 1360,
            height: 760,
            dark: false
        )

        var mutableSelectedDark = firstAlbumID
        let rackDark = RecordRackView(
            model: gridModel,
            rack: .constant(rackSnap),
            selectedID: Binding(get: { mutableSelectedDark }, set: { mutableSelectedDark = $0 }),
            sort: .artist,
            select: { mutableSelectedDark = $0.id },
            open: { _ in },
            flip: { _ in }
        )
        .background(WaveKReferencePalette.dark.instrumentPaper.color)

        try await capture(
            rackDark,
            name: "k_05_record_rack_dark",
            width: 1360,
            height: 760,
            dark: true
        )

        // 6. K4 Archive Editions Sheet (Light, full 3×3 live preview & active Standard export)
        let archiveSheet = ArchiveEditionSheet(albums: cards, selectedID: firstAlbumID)
            .background(WaveKReferencePalette.light.instrumentPaper.color)

        try await capture(
            archiveSheet,
            name: "k_06_archive_edition_sheet",
            width: 1060,
            height: 820,
            dark: false
        )

        // 7. K4 Real Exported Portrait Index (2400×3000) with multilingual CJK/German/Latin titles & missing-art tile
        let portraitItems = cards.prefix(9).map { card in
            ArchiveEditionItem(
                albumID: card.id,
                title: card.album,
                artist: card.displayArtist,
                year: card.year,
                artworkHash: card.artworkHash
            )
        }
        var artLookup: [String: Data] = [:]
        for item in portraitItems {
            if let hash = item.artworkHash, let data = try await state.database.fetchArtwork(hash: hash)?.data {
                artLookup[hash] = data
            }
        }
        let portraitPNG = try XCTUnwrap(ArchiveEditionRenderer.renderPNGData(
            items: portraitItems,
            options: ArchiveEditionOptions(
                gridSize: 3,
                format: .portrait,
                title: "東京レコード典蔵選集 · Listening Archive 1954–2018",
                showIndex: true,
                showArtistNames: true,
                treatment: .archivePaper
            ),
            hasStudioPass: true,
            artworkDataByHash: artLookup
        ))
        try portraitPNG.write(to: output.appendingPathComponent("k_07_archive_edition_portrait_multilingual.png"))
        XCTAssertGreaterThan(portraitPNG.count, 40_000)
    }
}

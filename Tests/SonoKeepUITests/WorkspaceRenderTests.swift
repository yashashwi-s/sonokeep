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
                             dark: Bool = false) async throws {
            guard wants(name) else { return }
            state.preferences.themePreset = theme
            state.preferences.accentColor = accent
            state.activeSheet = nil
            state.toast = nil
            let palette = SKTokens.palette(for: theme, accent: accent)
            let scheme = palette.preferredColorScheme ?? (dark ? .dark : .light)
            let size = NSSize(width: width, height: height)
            let root = view
                .environmentObject(state)
                .environment(\.skPalette, palette)
                .environment(\.skTextSize, state.preferences.textSize)
                .environment(\.skRowDensity, state.preferences.rowDensity)
                .environment(\.colorScheme, scheme)
                .environment(\.controlActiveState, .key)
                .tint(palette.buttonTint)
                .frame(width: width, height: height)
            let host = NSHostingView(rootView: root)
            host.frame = NSRect(origin: .zero, size: size)
            let window = NSWindow(contentRect: host.frame, styleMask: [.titled, .closable, .resizable],
                                  backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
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
    }
}

import AppKit
import SwiftUI
import XCTest
@testable import SonoKeepCore
@testable import SonoKeepAudio
@testable import SonoKeepMetadata
@testable import SonoKeepIntegrations
@testable import SonoKeepUI

@MainActor
final class V2ScreenshotCaptureTests: XCTestCase {
    func testCaptureAllV2RetinaScreenshots() async throws {
        guard ProcessInfo.processInfo.environment["SONOKEEP_CAPTURE_V2_SCREENSHOTS"] == "1" else {
            throw XCTSkip("Set SONOKEEP_CAPTURE_V2_SCREENSHOTS=1 to capture v2 Retina screenshots.")
        }

        let outputDirPath = ProcessInfo.processInfo.environment["SONOKEEP_V2_SCREENSHOT_DIR"]
            ?? FileManager.default.temporaryDirectory.appendingPathComponent("sonokeep_v2_screenshots").path
        let outputDir = URL(fileURLWithPath: outputDirPath, isDirectory: true)
        try FileManager.default.createDirectory(at: outputDir, withIntermediateDirectories: true)

        let tempDataDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("sonokeep_v2_shot_data_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDataDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDataDir) }

        let appState = AppState(appDataDirectory: tempDataDir)
        await appState.loadDemoLibrary()

        // H-2: Stage a real demo album folder + Bandcamp .zip inside WatchDownloads so Inbox renders real cards
        let inboxWatchDir = tempDataDir.appendingPathComponent("WatchDownloads", isDirectory: true)
        let stagedAlbumDir = inboxWatchDir.appendingPathComponent("Miles Vance Quartet - Midnight Sessions", isDirectory: true)
        try FileManager.default.createDirectory(at: stagedAlbumDir, withIntermediateDirectories: true)
        for sampleTrack in appState.allTracks.filter({ $0.album == "Indigo Sessions" }).prefix(2) {
            let src = URL(fileURLWithPath: sampleTrack.filePath)
            let dst = stagedAlbumDir.appendingPathComponent(src.lastPathComponent)
            try? FileManager.default.copyItem(at: src, to: dst)
        }
        let dummyZip = inboxWatchDir.appendingPathComponent("Radiohead - Kid A.zip")
        try? Data([0x50, 0x4B, 0x05, 0x06] + Array(repeating: UInt8(0), count: 18)).write(to: dummyZip)
        appState.preferences.inboxWatchFolders = [inboxWatchDir.path]
        appState.inboxWatchAlbumCount = 2

        // Portable & Folder Sync target (live) + Coming Soon iPhone & Android targets
        let portableDir = tempDataDir.appendingPathComponent("Rockbox-iPod", isDirectory: true)
        try FileManager.default.createDirectory(at: portableDir.appendingPathComponent(".rockbox"), withIntermediateDirectories: true)
        let portableID = UUID()
        let companionID = UUID()
        let androidID = UUID()
        appState.pairedDevices = [
            PairedDeviceDescriptor(id: portableID, name: "Rockbox iPod", kind: .portableFolder, mountURL: portableDir, isConnected: true),
            PairedDeviceDescriptor(id: companionID, name: "iPhone", kind: .iphoneCompanion, mountURL: nil, isConnected: false),
            PairedDeviceDescriptor(id: androidID, name: "Android", kind: .brimdropAndroid, mountURL: nil, isConnected: false)
        ]

        // H-4: Seed a realistic quality-ranked duplicate cluster (genuine 16/44.1 vs upsampled 24/48)
        if let genuine = appState.allTracks.first(where: { $0.spectralVerdict == SpectralVerdict.verifiedLossless.rawValue }),
           let suspect = appState.allTracks.first(where: { $0.spectralVerdict == SpectralVerdict.upsampled44to48.rawValue }) {
            appState.latestDuplicateGroups = [
                DuplicateGroup(
                    method: .tags,
                    matchKey: "indigo-sessions-demo",
                    confidence: 0.96,
                    trackIDs: [genuine.id, suspect.id],
                    recommendedKeepTrackID: genuine.id,
                    qualityScores: [genuine.id: 95.0, suspect.id: 62.0],
                    reason: "Matching artist and track metadata"
                )
            ]
            DuplicateUndoSessionStore.shared.hasScanned = true
        }

        // Select first track (stopped state, so P2-4 & P2-5 can be verified!)
        if let first = appState.allTracks.first {
            appState.selectedTrackIDs = [first.id]
            appState.currentTrack = first
            appState.activeRadioSeedTrack = first
        }
        // Clear toast before captures so no transient demo toast obscures content
        appState.toast = nil

        func capture<V: View>(
            _ view: V,
            filename: String,
            width: CGFloat = 1440,
            height: CGFloat = 900,
            appearance: NSAppearance.Name = .darkAqua,
            settleMs: UInt64 = 650
        ) async throws {
            let root = view
                .environmentObject(appState)
                .environment(\.skPalette, SKTokens.palette(for: appState.preferences.themePreset))
                .environment(\.skTextSize, appState.preferences.textSize)
                .frame(width: width, height: height)

            let hosting = NSHostingView(rootView: root)
            hosting.frame = NSRect(x: 0, y: 0, width: width, height: height)
            hosting.wantsLayer = true

            let window = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: width, height: height),
                styleMask: [.titled, .closable, .resizable, .fullSizeContentView],
                backing: .buffered,
                defer: false
            )
            window.appearance = NSAppearance(named: appearance)
            window.contentView = hosting
            window.orderFrontRegardless()
            window.layoutIfNeeded()
            hosting.layoutSubtreeIfNeeded()

            try await Task.sleep(nanoseconds: settleMs * 1_000_000)
            window.layoutIfNeeded()
            hosting.layoutSubtreeIfNeeded()
            window.displayIfNeeded()

            let scale: CGFloat = 2.0
            let pixelW = Int(width * scale)
            let pixelH = Int(height * scale)
            guard let rep = NSBitmapImageRep(
                bitmapDataPlanes: nil,
                pixelsWide: pixelW,
                pixelsHigh: pixelH,
                bitsPerSample: 8,
                samplesPerPixel: 4,
                hasAlpha: true,
                isPlanar: false,
                colorSpaceName: .deviceRGB,
                bytesPerRow: 0,
                bitsPerPixel: 0
            ) else {
                XCTFail("Failed to allocate bitmap rep for \(filename)")
                return
            }
            rep.size = NSSize(width: width, height: height)
            hosting.cacheDisplay(in: hosting.bounds, to: rep)

            guard let png = rep.representation(using: .png, properties: [:]) else {
                XCTFail("Failed to encode PNG for \(filename)")
                return
            }
            let outURL = outputDir.appendingPathComponent(filename)
            try png.write(to: outURL)
            window.orderOut(nil)
            XCTAssertGreaterThan(png.count, 8_000, "Screenshot \(filename) unexpectedly tiny (\(png.count) bytes)")
        }

        // 1. Studio Dark - All Tracks + Browser + Inspector Details/Quality
        appState.preferences.themePreset = .studio
        appState.preferences.textSize = .standard
        appState.destination = .allTracks
        appState.showColumnBrowser = true
        appState.showInspector = true
        appState.inspectorTab = .details
        try await capture(MainWindowView(), filename: "01-library-browser-dark.png", appearance: .darkAqua)

        // 2. Braun Paper theme + Large text size
        appState.preferences.themePreset = .braunPaper
        appState.preferences.textSize = .large
        appState.destination = .allTracks
        try await capture(MainWindowView(), filename: "02-braun-paper-theme.png", appearance: .aqua)

        // 3. Braun Graphite - Albums + Type chip + On This Day shelf
        appState.preferences.themePreset = .braunGraphite
        appState.preferences.textSize = .standard
        appState.showInspector = false
        appState.destination = .albums
        try await capture(MainWindowView(), filename: "03-albums-on-this-day.png", appearance: .darkAqua)

        // 4. Braun Graphite - New Music Inbox (with real staged album + Bandcamp archive)
        appState.preferences.themePreset = .braunGraphite
        appState.destination = .inbox
        try await capture(MainWindowView(), filename: "04-inbox.png", appearance: .darkAqua, settleMs: 1200)

        // 5. Spectrogram Sheet (880x560) in crisp Grayscale Ink with zero overlapping dB labels
        if let suspectTrack = appState.allTracks.first(where: { $0.spectralVerdict == SpectralVerdict.upsampled44to48.rawValue }) ?? appState.allTracks.first {
            let analyzer = SpectralIntegrityAnalyzer()
            let opts = SpectrogramRenderOptions(
                width: 1760,
                height: 880,
                fftSize: 4096,
                palette: .grayscaleInk,
                frequencyScale: .linear,
                channelMode: .mid,
                minDb: -120.0,
                maxDb: 0.0,
                drawLegendText: false,
                drawOverlayLabels: false
            )
            let result = try? await analyzer.analyze(track: suspectTrack, renderSpectrogram: true, options: opts)
            try await capture(
                SpectrogramSheetView(track: suspectTrack, initialResult: result),
                filename: "05-spectrogram.png",
                width: 880,
                height: 560,
                appearance: .aqua,
                settleMs: 750
            )
        }

        // 6. Collection Insights Overview (Braun Paper, fixed bar thickness, distinct caution hue)
        appState.preferences.themePreset = .braunPaper
        appState.destination = .insights(.overview)
        try await capture(MainWindowView(), filename: "06-insights-overview.png", appearance: .aqua, settleMs: 900)

        // 7. Year in Review (Braun Paper 12-col editorial report, fully loaded)
        appState.preferences.themePreset = .braunPaper
        appState.destination = .insights(.yearInReview)
        try await capture(MainWindowView(), filename: "07-year-in-review.png", appearance: .aqua, settleMs: 1400)

        // 8. Sonic Radio (settled queue + mode badge + 4 station tiles)
        appState.preferences.themePreset = .braunGraphite
        appState.destination = .radio
        try await capture(MainWindowView(), filename: "08-radio.png", appearance: .darkAqua, settleMs: 1200)

        // 9. Quality-Aware Duplicate Matrix (populated cluster: genuine 16/44.1 vs upsampled 24/48)
        appState.destination = .duplicateFinder
        try await capture(MainWindowView(), filename: "09-duplicates-matrix.png", appearance: .darkAqua, settleMs: 750)

        // 10. Devices / Sync Hub (Live Portable & Folder Sync for Rockbox iPod / DAP / SD / USB / Car)
        appState.destination = .device(portableID)
        try await capture(MainWindowView(), filename: "10-devices-hub.png", appearance: .darkAqua, settleMs: 750)
    }
}

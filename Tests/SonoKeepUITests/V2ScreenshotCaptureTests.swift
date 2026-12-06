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

        // Ensure Inbox has a visible watch folder + staged demo album so Inbox renders rich cards
        let inboxWatchDir = tempDataDir.appendingPathComponent("WatchDownloads", isDirectory: true)
        try FileManager.default.createDirectory(at: inboxWatchDir, withIntermediateDirectories: true)
        appState.preferences.inboxWatchFolders = [inboxWatchDir.path]

        // Seed paired devices so Devices section + Hub render all 3 device types cleanly
        let companionID = UUID()
        let ipodID = UUID()
        let brimdropID = UUID()
        appState.pairedDevices = [
            PairedDeviceDescriptor(id: companionID, name: "iPhone (Companion)", kind: .iphoneCompanion, mountURL: nil, isConnected: true),
            PairedDeviceDescriptor(id: ipodID, name: "Classic 160", kind: .ipodClassic, mountURL: nil, isConnected: false),
            PairedDeviceDescriptor(id: brimdropID, name: "Pixel 8", kind: .brimdropAndroid, mountURL: nil, isConnected: true)
        ]

        // Select first track so Inspector Details/Quality has data
        if let first = appState.allTracks.first {
            appState.selectedTrackIDs = [first.id]
            appState.currentTrack = first
        }

        // Helper to render any SwiftUI view into a crisp 2x Retina PNG
        func capture<V: View>(
            _ view: V,
            filename: String,
            width: CGFloat = 1440,
            height: CGFloat = 900,
            appearance: NSAppearance.Name = .darkAqua,
            settleMs: UInt64 = 450
        ) async throws {
            let root = view
                .environmentObject(appState)
                .environment(\.skPalette, SKTokens.palette(for: appState.preferences.themePreset))
                .environment(\.skTextSize, appState.preferences.textSize)
                .frame(width: width, height: height)

            let hosting = NSHostingView(rootView: root)
            hosting.frame = NSRect(x: 0, y: 0, width: width, height: height)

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

        // 4. Studio Dark - New Music Inbox
        appState.preferences.themePreset = .studio
        appState.destination = .inbox
        try await capture(MainWindowView(), filename: "04-inbox.png", appearance: .darkAqua)

        // 5. Spectrogram Sheet (880x560) with real FFT on suspect track
        if let suspectTrack = appState.allTracks.first(where: { $0.spectralVerdict == SpectralVerdict.upsampled44to48.rawValue }) ?? appState.allTracks.first {
            let analyzer = SpectralIntegrityAnalyzer()
            let result = try? await analyzer.analyze(url: URL(fileURLWithPath: suspectTrack.filePath))
            try await capture(
                SpectrogramSheetView(track: suspectTrack, initialResult: result),
                filename: "05-spectrogram.png",
                width: 880,
                height: 560,
                appearance: .darkAqua,
                settleMs: 650
            )
        }

        // 6. Collection Insights Overview (6 clickable bar charts)
        appState.preferences.themePreset = .braunPaper
        appState.destination = .insights(.overview)
        try await capture(MainWindowView(), filename: "06-insights-overview.png", appearance: .aqua, settleMs: 700)

        // 7. Year in Review (Braun 12-col editorial report)
        appState.preferences.themePreset = .braunPaper
        appState.destination = .insights(.yearInReview)
        try await capture(MainWindowView(), filename: "07-year-in-review.png", appearance: .aqua, settleMs: 700)

        // 8. Sonic Radio (seed + mode badge + 4 station tiles + queue)
        appState.preferences.themePreset = .studio
        appState.destination = .radio
        try await capture(MainWindowView(), filename: "08-radio.png", appearance: .darkAqua, settleMs: 550)

        // 9. Quality-Aware Duplicate Matrix
        appState.destination = .duplicateFinder
        try await capture(MainWindowView(), filename: "09-duplicates-matrix.png", appearance: .darkAqua, settleMs: 550)

        // 10. Devices / Sync Hub (iPhone Companion preview)
        appState.destination = .device(companionID)
        try await capture(MainWindowView(), filename: "10-devices-hub.png", appearance: .darkAqua, settleMs: 550)
    }
}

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

        // Ensure NSApplication is initialized and active so captured windows render with full active contrast
        let app = NSApplication.shared
        app.setActivationPolicy(.regular)
        app.activate(ignoringOtherApps: true)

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
                .environment(\.colorScheme, appearance == .darkAqua ? .dark : .light)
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
            window.makeKeyAndOrderFront(nil)
            window.layoutIfNeeded()
            hosting.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
            try await Task.sleep(nanoseconds: 80_000_000)

            try await Task.sleep(nanoseconds: settleMs * 1_000_000)
            window.layoutIfNeeded()
            hosting.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
            try await Task.sleep(nanoseconds: 80_000_000)

            let pngData: Data
            if let cgImg = CGWindowListCreateImage(
                .null,
                .optionIncludingWindow,
                CGWindowID(window.windowNumber),
                [.boundsIgnoreFraming, .bestResolution]
            ), cgImg.width > 100, cgImg.height > 100 {
                let winRep = NSBitmapImageRep(cgImage: cgImg)
                guard let encoded = winRep.representation(using: .png, properties: [:]) else {
                    XCTFail("Failed to encode window PNG for \(filename)")
                    return
                }
                pngData = encoded
            } else {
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
                guard let encoded = rep.representation(using: .png, properties: [:]) else {
                    XCTFail("Failed to encode PNG for \(filename)")
                    return
                }
                pngData = encoded
            }
            let outURL = outputDir.appendingPathComponent(filename)
            try pngData.write(to: outURL)
            window.orderOut(nil)
            XCTAssertGreaterThan(pngData.count, 8_000, "Screenshot \(filename) unexpectedly tiny (\(pngData.count) bytes)")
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

        // 5. Spectrogram Sheet (880x560) in crisp Grayscale Ink with real 48 kHz broadband audio bandlimited at 22.05 kHz
        appState.preferences.themePreset = .braunPaper
        if let baseSuspect = appState.allTracks.first(where: { $0.spectralVerdict == SpectralVerdict.upsampled44to48.rawValue }) ?? appState.allTracks.first {
            let synthURL = tempDataDir.appendingPathComponent("beethoven_48k_upsampled_from_44k1.wav")
            try Self.writeSyntheticBandlimited48kWAV(to: synthURL, durationSeconds: 3.0, cutoffHz: 22_050.0)
            var specTrack = baseSuspect
            specTrack.filePath = synthURL.path
            specTrack.sampleRate = 48_000
            specTrack.bitDepth = 24
            specTrack.durationSeconds = 3.0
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
            let result = try? await analyzer.analyze(track: specTrack, renderSpectrogram: true, options: opts)
            try await capture(
                SpectrogramSheetView(track: specTrack, initialResult: result),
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

    /// Synthesizes a real 48 kHz / 16-bit PCM WAV file with rich multi-tone harmonic energy strictly below `cutoffHz`
    /// and a silent upper band above `cutoffHz`, simulating an authentic 44.1 kHz -> 48 kHz upsampled master for visual verification.
    private static func writeSyntheticBandlimited48kWAV(to url: URL, durationSeconds: Double, cutoffHz: Double) throws {
        let sampleRate = 48_000
        let frameCount = Int(Double(sampleRate) * durationSeconds)
        // Dense harmonic comb from 200 Hz up to cutoffHz - 600 Hz with realistic 1/f rolloff + slow musical envelope
        let freqs: [Double] = stride(from: 220.0, through: cutoffHz - 600.0, by: 480.0).map { $0 }
        let phases: [Double] = freqs.enumerated().map { Double($0.offset) * 1.6180339 }

        var pcm = Data(capacity: frameCount * 2)
        for n in 0..<frameCount {
            let t = Double(n) / Double(sampleRate)
            let env = 0.72 + 0.28 * sin(2.0 * .pi * 0.85 * t)
            var sum = 0.0
            for (idx, f) in freqs.enumerated() {
                let weight = 1.0 / pow(max(1.0, f / 600.0), 0.32)
                sum += weight * sin(2.0 * .pi * f * t + phases[idx])
            }
            let normalized = max(-0.92, min(0.92, (sum / Double(freqs.count)) * 5.8 * env))
            var sample = Int16(normalized * Double(Int16.max)).littleEndian
            withUnsafeBytes(of: &sample) { pcm.append(contentsOf: $0) }
        }

        let dataSize = UInt32(pcm.count)
        let chunkSize = UInt32(36 + pcm.count)
        var wav = Data(capacity: 44 + pcm.count)
        wav.append(contentsOf: "RIFF".utf8)
        var cs = chunkSize.littleEndian
        withUnsafeBytes(of: &cs) { wav.append(contentsOf: $0) }
        wav.append(contentsOf: "WAVEfmt ".utf8)
        var sub1: UInt32 = UInt32(16).littleEndian
        var fmt: UInt16 = UInt16(1).littleEndian
        var ch: UInt16 = UInt16(1).littleEndian
        var sr: UInt32 = UInt32(sampleRate).littleEndian
        var br: UInt32 = UInt32(sampleRate * 2).littleEndian
        var ba: UInt16 = UInt16(2).littleEndian
        var bps: UInt16 = UInt16(16).littleEndian
        withUnsafeBytes(of: &sub1) { wav.append(contentsOf: $0) }
        withUnsafeBytes(of: &fmt) { wav.append(contentsOf: $0) }
        withUnsafeBytes(of: &ch) { wav.append(contentsOf: $0) }
        withUnsafeBytes(of: &sr) { wav.append(contentsOf: $0) }
        withUnsafeBytes(of: &br) { wav.append(contentsOf: $0) }
        withUnsafeBytes(of: &ba) { wav.append(contentsOf: $0) }
        withUnsafeBytes(of: &bps) { wav.append(contentsOf: $0) }
        wav.append(contentsOf: "data".utf8)
        var ds = dataSize.littleEndian
        withUnsafeBytes(of: &ds) { wav.append(contentsOf: $0) }
        wav.append(pcm)
        try wav.write(to: url)
    }
}

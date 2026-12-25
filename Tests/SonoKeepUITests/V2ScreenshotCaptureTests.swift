import AppKit
import SwiftUI
import XCTest
@testable import SonoKeepCore
@testable import SonoKeepAudio
@testable import SonoKeepMetadata
@testable import SonoKeepIntegrations
@testable import SonoKeepUI

/// Forces AppKit/SwiftUI controls, prominent buttons, sidebar, and table selections to render in full active key-window contrast
/// during headless `xctest` captures (fixes H-6 inactive window dimming).
private final class AlwaysActiveCaptureWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
    override var isKeyWindow: Bool { true }
    override var isMainWindow: Bool { true }
}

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
            .appendingPathComponent("SonoKeepDemo-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDataDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDataDir) }

        let appState = AppState(appDataDirectory: tempDataDir)
        await appState.loadDemoLibrary()

        // H-2: Stage a real demo album folder + fictional 4 KB ZIP archive inside WatchDownloads
        let inboxWatchDir = tempDataDir.appendingPathComponent("WatchDownloads", isDirectory: true)
        let stagedAlbumDir = inboxWatchDir.appendingPathComponent("Miles Vance Quartet - Midnight Sessions", isDirectory: true)
        try FileManager.default.createDirectory(at: stagedAlbumDir, withIntermediateDirectories: true)
        for sampleTrack in appState.allTracks.filter({ $0.album == "Indigo Sessions" }).prefix(2) {
            let src = URL(fileURLWithPath: sampleTrack.filePath)
            let dst = stagedAlbumDir.appendingPathComponent(src.lastPathComponent)
            try? FileManager.default.copyItem(at: src, to: dst)
        }
        let demoArchiveURL = inboxWatchDir.appendingPathComponent("The Lanterns - Sunlit Acoustic EP.zip")
        // Valid 4 KB ZIP placeholder so size displays realistically (never "0 KB") and uses a fictional demo artist
        var zipPayload = Data([0x50, 0x4B, 0x05, 0x06] + Array(repeating: UInt8(0), count: 18))
        zipPayload.append(Data(repeating: 0x20, count: 4096))
        try? zipPayload.write(to: demoArchiveURL)
        appState.preferences.inboxWatchFolders = [inboxWatchDir.path]
        appState.inboxWatchAlbumCount = 2

        // Live Portable & Folder Sync target ONLY in sidebar (P1-23: iPhone & Android Coming Soon live inside the hub, never as fake sidebar rows)
        let portableDir = tempDataDir.appendingPathComponent("Rockbox-iPod", isDirectory: true)
        try FileManager.default.createDirectory(at: portableDir.appendingPathComponent(".rockbox"), withIntermediateDirectories: true)
        let portableID = UUID()
        var rockboxProfile = PortableSyncProfile.defaultProfile(for: .rockboxIPod, name: "Rockbox iPod", destinationURL: portableDir)
        rockboxProfile.syncEntireLibrary = true
        appState.pairedDevices = [
            PairedDeviceDescriptor(
                id: portableID,
                name: "Rockbox iPod",
                kind: .portableFolder,
                mountURL: portableDir,
                isConnected: true,
                portableProfile: rockboxProfile
            )
        ]

        // H-8: Seed a realistic duplicate cluster of TWO COPIES OF THE SAME TRACK (consistent with 01's WAV 24/96 Midnight Blue)
        // Copy 1: genuine 24/96 WAV (verified hi-res) vs Copy 2: upsampled 24/48 WAV (cliff at 21.6 kHz, ranked BELOW genuine!)
        if let baseTrack = appState.allTracks.first(where: { $0.displayTitle == "Midnight Blue" }) ?? appState.allTracks.first {
            var genuineCopy = baseTrack
            genuineCopy.id = UUID()
            genuineCopy.sampleRate = 96_000
            genuineCopy.bitDepth = 24
            genuineCopy.dynamicRangeDR = 13
            genuineCopy.playCount = 18
            genuineCopy.rating = 100
            genuineCopy.spectralVerdict = SpectralVerdict.verifiedHiRes.rawValue
            genuineCopy.effectiveCutoffHz = 41_200
            genuineCopy.filePath = tempDataDir.appendingPathComponent("Library/Indigo Sessions/01 Midnight Blue.wav").path

            var upsampledCopy = baseTrack
            upsampledCopy.id = UUID()
            upsampledCopy.sampleRate = 48_000
            upsampledCopy.bitDepth = 24
            upsampledCopy.dynamicRangeDR = 11
            upsampledCopy.playCount = 12
            upsampledCopy.rating = 80
            upsampledCopy.spectralVerdict = SpectralVerdict.upsampled44to48.rawValue
            upsampledCopy.effectiveCutoffHz = 21_610
            upsampledCopy.filePath = tempDataDir.appendingPathComponent("Downloads/01 Midnight Blue (24-48).wav").path

            appState.tracksByID[genuineCopy.id] = genuineCopy
            appState.tracksByID[upsampledCopy.id] = upsampledCopy
            appState.latestDuplicateGroups = [
                DuplicateGroup(
                    method: .tags,
                    matchKey: "midnight-blue-dup-demo",
                    confidence: 0.99,
                    trackIDs: [genuineCopy.id, upsampledCopy.id],
                    recommendedKeepTrackID: genuineCopy.id,
                    qualityScores: [genuineCopy.id: 95.0, upsampledCopy.id: 56.0],
                    reason: "Same artist, album, and track title"
                )
            ]
            DuplicateUndoSessionStore.shared.hasScanned = true
        }

        // Select first track (stopped state, so transport shows duration & zero active signal-path dot)
        if let first = appState.allTracks.first {
            appState.selectedTrackIDs = [first.id]
            appState.currentTrack = first
            appState.activeRadioSeedTrack = first
        }
        appState.toast = nil
        appState.preferences.hasCompletedOnboarding = true
        appState.preferences.tagWritePolicy = .canWriteTags
        appState.activeSheet = nil

        let app = NSApplication.shared
        app.setActivationPolicy(.regular)
        app.finishLaunching()
        NSRunningApplication.current.activate(options: [.activateAllWindows, .activateIgnoringOtherApps])
        app.activate(ignoringOtherApps: true)
        try await Task.sleep(nanoseconds: 150_000_000)

        func capture<V: View>(
            _ view: V,
            filename: String,
            width: CGFloat = 1440,
            height: CGFloat = 900,
            appearance: NSAppearance.Name = .darkAqua,
            windowTitle: String = "SonoKeep",
            settleMs: UInt64 = 700
        ) async throws -> NSBitmapImageRep {
            let activePalette = SKTokens.palette(for: appState.preferences.themePreset)
            let root = view
                .environmentObject(appState)
                .environment(\.skPalette, activePalette)
                .environment(\.skTextSize, appState.preferences.textSize)
                .environment(\.colorScheme, appearance == .darkAqua ? .dark : .light)
                .environment(\.controlActiveState, .key)
                .frame(width: width, height: height)

            let hosting = NSHostingView(rootView: root)
            hosting.frame = NSRect(x: 0, y: 0, width: width, height: height)
            hosting.wantsLayer = true

            let window = AlwaysActiveCaptureWindow(
                contentRect: NSRect(x: 0, y: 0, width: width, height: height),
                styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                backing: .buffered,
                defer: false
            )
            window.title = windowTitle
            window.appearance = NSAppearance(named: appearance)
            window.isOpaque = true
            window.backgroundColor = NSColor(activePalette.background)
            window.contentView = hosting
            window.center()
            NSRunningApplication.current.activate(options: [.activateAllWindows, .activateIgnoringOtherApps])
            app.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
            window.orderFrontRegardless()
            NotificationCenter.default.post(name: NSApplication.didBecomeActiveNotification, object: app)
            NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: window)
            NotificationCenter.default.post(name: NSWindow.didBecomeMainNotification, object: window)
            window.layoutIfNeeded()
            hosting.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
            try await Task.sleep(nanoseconds: 80_000_000)

            try await Task.sleep(nanoseconds: settleMs * 1_000_000)
            NSRunningApplication.current.activate(options: [.activateAllWindows, .activateIgnoringOtherApps])
            app.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
            window.layoutIfNeeded()
            hosting.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
            try await Task.sleep(nanoseconds: 80_000_000)

            let outRep: NSBitmapImageRep
            if let cgImg = CGWindowListCreateImage(
                .null,
                .optionIncludingWindow,
                CGWindowID(window.windowNumber),
                [.boundsIgnoreFraming, .bestResolution]
            ), cgImg.width > 100, cgImg.height > 100 {
                outRep = NSBitmapImageRep(cgImage: cgImg)
            } else {
                let scale: CGFloat = 2.0
                let rep = NSBitmapImageRep(
                    bitmapDataPlanes: nil,
                    pixelsWide: Int(width * scale),
                    pixelsHigh: Int(height * scale),
                    bitsPerSample: 8,
                    samplesPerPixel: 4,
                    hasAlpha: true,
                    isPlanar: false,
                    colorSpaceName: .deviceRGB,
                    bytesPerRow: 0,
                    bitsPerPixel: 0
                )!
                rep.size = NSSize(width: width, height: height)
                hosting.cacheDisplay(in: hosting.bounds, to: rep)
                outRep = rep
            }

            guard let pngData = outRep.representation(using: .png, properties: [:]) else {
                XCTFail("Failed to encode PNG for \(filename)")
                return outRep
            }
            let outURL = outputDir.appendingPathComponent(filename)
            try pngData.write(to: outURL)
            window.orderOut(nil)
            XCTAssertGreaterThan(pngData.count, 8_000, "Screenshot \(filename) unexpectedly tiny (\(pngData.count) bytes)")
            return outRep
        }

        // 1. Studio Dark - All Tracks + Browser + Inspector Details/Quality
        appState.preferences.themePreset = .studio
        appState.preferences.textSize = .standard
        appState.destination = .allTracks
        appState.showColumnBrowser = true
        appState.showInspector = true
        appState.inspectorTab = .details
        _ = try await capture(MainWindowView(), filename: "01-library-browser-dark.png", appearance: .darkAqua)

        // 2. Braun Paper theme + Large text size
        appState.preferences.themePreset = .braunPaper
        appState.preferences.textSize = .large
        appState.destination = .allTracks
        let paperRep = try await capture(MainWindowView(), filename: "02-braun-paper-theme.png", appearance: .aqua)
        // H-6 contrast assertion: confirm Braun Paper background is bright warm paper (luminance > 0.88), not washed-out grey!
        if let sampleColor = paperRep.colorAt(x: paperRep.pixelsWide / 2, y: paperRep.pixelsHigh - 180)?.usingColorSpace(.sRGB) {
            XCTAssertGreaterThan(sampleColor.redComponent, 0.85, "02-braun-paper-theme.png appears washed out (R=\(sampleColor.redComponent))")
        }

        // 3. Braun Graphite - Albums + Type chip + On This Day shelf
        appState.preferences.themePreset = .braunGraphite
        appState.preferences.textSize = .standard
        appState.showInspector = false
        appState.destination = .albums
        _ = try await capture(MainWindowView(), filename: "03-albums-on-this-day.png", appearance: .darkAqua)

        // 4. Braun Graphite - New Music Inbox (with real staged album + fictional ZIP archive)
        appState.preferences.themePreset = .braunGraphite
        appState.destination = .inbox
        _ = try await capture(MainWindowView(), filename: "04-inbox.png", appearance: .darkAqua, settleMs: 1200)

        // 5. H-7: Spectrogram Sheet (880x560) in crisp Grayscale Ink with REAL 24-bit / 48 kHz WAV bandlimited strictly at 22.05 kHz
        appState.preferences.themePreset = .braunPaper
        if let baseSuspect = appState.allTracks.first(where: { $0.spectralVerdict == SpectralVerdict.upsampled44to48.rawValue }) ?? appState.allTracks.first {
            let synthURL = tempDataDir.appendingPathComponent("symphony9_24bit_48k_upsampled_from_44k1.wav")
            try Self.writeSyntheticBandlimited24Bit48kWAV(to: synthURL, durationSeconds: 3.0, maxFreqHz: 21_800.0)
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
            let result = try await analyzer.analyze(track: specTrack, renderSpectrogram: true, options: opts)
            XCTAssertEqual(result.verdict, .upsampled44to48, "H-7: Synthetic 24/48 upsampled WAV must classify as .upsampled44to48 (got \(result.verdict.rawValue), cutoff=\(result.effectiveCutoffHz))")
            _ = try await capture(
                SpectrogramSheetView(track: specTrack, initialResult: result),
                filename: "05-spectrogram.png",
                width: 880,
                height: 560,
                appearance: .aqua,
                windowTitle: specTrack.displayTitle,
                settleMs: 750
            )
        }

        // 6. Collection Insights Overview (Braun Paper, centered bar labels, WCAG AA caution text, Scan button)
        appState.preferences.themePreset = .braunPaper
        appState.destination = .insights(.overview)
        _ = try await capture(MainWindowView(), filename: "06-insights-overview.png", appearance: .aqua, settleMs: 900)

        // 7. Year in Review (Braun Paper 12-col editorial report, trailing chevron, fully loaded)
        appState.preferences.themePreset = .braunPaper
        appState.destination = .insights(.yearInReview)
        _ = try await capture(MainWindowView(), filename: "07-year-in-review.png", appearance: .aqua, settleMs: 1400)

        // 8. Sonic Radio (settled queue + mode badge + 4 station tiles + horizontal Discovery bar)
        appState.preferences.themePreset = .braunGraphite
        appState.destination = .radio
        _ = try await capture(MainWindowView(), filename: "08-radio.png", appearance: .darkAqua, settleMs: 1200)

        // 9. Quality-Aware Duplicate Matrix (same track: genuine 16/44.1 vs upsampled 24/48)
        appState.destination = .duplicateFinder
        _ = try await capture(MainWindowView(), filename: "09-duplicates-matrix.png", appearance: .darkAqua, settleMs: 750)

        // 10. Devices / Sync Hub (Live Portable & Folder Sync for Rockbox iPod + real status + Coming Soon mobile note)
        appState.destination = .device(portableID)
        _ = try await capture(MainWindowView(), filename: "10-devices-hub.png", appearance: .darkAqua, settleMs: 900)
    }

    /// H-7: Synthesizes a clean, unclipped 24-bit / 48 kHz PCM WAV with dense multi-tone harmonic energy strictly <= `maxFreqHz`
    /// and -140 dB silence above 22.05 kHz (zero clipping distortion above 22.05 kHz), simulating a real 44.1 kHz -> 48 kHz upsample.
    private static func writeSyntheticBandlimited24Bit48kWAV(to url: URL, durationSeconds: Double, maxFreqHz: Double) throws {
        let sampleRate = 48_000
        let frameCount = Int(Double(sampleRate) * durationSeconds)
        let freqs: [Double] = stride(from: 240.0, through: maxFreqHz, by: 520.0).map { $0 }
        let phases: [Double] = freqs.enumerated().map { Double($0.offset) * 1.6180339 }
        let weights: [Double] = freqs.map { f in 1.0 / pow(max(1.0, f / 600.0), 0.25) }
        let weightSum = max(1.0, weights.reduce(0, +))

        var pcm = Data(capacity: frameCount * 3)
        let scale24 = 8_388_607.0 * 0.65 // Strictly unclipped peak (<= 0.65 FS)
        for n in 0..<frameCount {
            let t = Double(n) / Double(sampleRate)
            // Smooth Hann fade-in/out over 20ms at edges so zero step-edge broadband clicks occur
            let fadeFrames = 960
            let fade: Double
            if n < fadeFrames {
                fade = 0.5 * (1.0 - cos(.pi * Double(n) / Double(fadeFrames)))
            } else if n > frameCount - fadeFrames {
                fade = 0.5 * (1.0 - cos(.pi * Double(frameCount - n) / Double(fadeFrames)))
            } else {
                fade = 1.0
            }
            let env = (0.78 + 0.22 * sin(2.0 * .pi * 0.75 * t)) * fade
            var sum = 0.0
            for idx in 0..<freqs.count {
                sum += weights[idx] * sin(2.0 * .pi * freqs[idx] * t + phases[idx])
            }
            let sampleDouble = (sum / weightSum) * scale24 * env
            let val = Int32(max(-8_388_607.0, min(8_388_607.0, sampleDouble.rounded())))
            pcm.append(UInt8(val & 0xFF))
            pcm.append(UInt8((val >> 8) & 0xFF))
            pcm.append(UInt8((val >> 16) & 0xFF))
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
        var br: UInt32 = UInt32(sampleRate * 3).littleEndian
        var ba: UInt16 = UInt16(3).littleEndian
        var bps: UInt16 = UInt16(24).littleEndian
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

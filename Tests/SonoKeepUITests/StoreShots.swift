import AppKit
import SonoKeepAudio
import SonoKeepIntegrations
import SonoKeepSync
import SwiftUI
import XCTest
@testable import SonoKeepCore
@testable import SonoKeepUI

/// The virtual display is 1x; everything must be drawn at the picture's own scale.
private final class ScaledWindow: NSWindow {
    static var scale: CGFloat = 3
    override var backingScaleFactor: CGFloat { Self.scale }
    // Bars and switches are grey in a window that is not in front.
    override var isKeyWindow: Bool { true }
    override var isMainWindow: Bool { true }
    @objc(hasKeyAppearance) func shotKey() -> Bool { true }
    @objc(hasMainAppearance) func shotMain() -> Bool { true }
    @objc(_hasActiveAppearance) func shotActive() -> Bool { true }
    @objc(_hasActiveControls) func shotControls() -> Bool { true }
}

/// Temporary branch only: draws the Mac app's windows for the store pictures.
@MainActor
final class StoreShots: XCTestCase {
    private func merge(_ a: [String: Any], _ b: [String: Any]) -> [String: Any] {
        a.merging(b) { x, y in
            if let y = y as? [String: Any], y["!"] != nil { return y.filter { $0.key != "!" } }
            if let x = x as? [String: Any], let y = y as? [String: Any] { return self.merge(x, y) }
            return y
        }
    }
    private func patched<T: Codable>(_ v: T, _ p: Any?) throws -> T {
        guard let p = p as? [String: Any] else { return v }
        let base = try JSONSerialization.jsonObject(with: JSONEncoder().encode(v)) as? [String: Any] ?? [:]
        return try JSONDecoder().decode(T.self, from: JSONSerialization.data(withJSONObject: merge(base, p)))
    }

    func testShots() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let job = env["SHOTS"], let lib = env["SHOTS_LIB"], let out = env["SHOTS_OUT"] else { throw XCTSkip("store pictures only") }
        let shots = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: job))) as? [[String: Any]])
        let output = URL(fileURLWithPath: out, isDirectory: true)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("shots-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        _ = NSApplication.shared
        let copy = scratch.appendingPathComponent("lib.sqlite")
        try FileManager.default.copyItem(atPath: lib, toPath: copy.path)
        let old = try LibraryDatabase(url: copy)
        let state = AppState(appDataDirectory: scratch, inMemory: true)
        state.preferences.hasCompletedOnboarding = true
        state.preferences.hasChosenStartingView = true
        state.preferences.spotlightIndexingEnabled = false
        for s in try await old.fetchSources() { try await state.database.upsertSource(s) }
        let tracks = try await old.fetchAllTracks()
        var seen = Set<String>()
        for h in tracks.compactMap(\.artworkHash) where seen.insert(h).inserted {
            if let a = try await old.fetchArtwork(hash: h) {
                try await state.database.saveArtwork(hash: a.hash, mimeType: a.mimeType, width: a.width, height: a.height, data: a.data)
                state.artworkCache.store(hash: a.hash, data: a.data)
            }
        }
        try await state.database.upsertTracks(tracks)
        for p in try await old.fetchManualPlaylists() { try await state.database.upsertManualPlaylist(p) }
        state.sources = try await state.database.fetchSources().map { var s = $0; s.isOnline = true; return s }
        state.manualPlaylists = try await state.database.fetchManualPlaylists()
        state.smartPlaylists = try await state.database.fetchSmartPlaylists()
        await state.reloadTracksFromDatabase()
        print("SHOT songs", state.allTracks.count)

        let phone = SyncPeerRecord(peerID: "phone", displayName: "My iPhone", deviceModel: "iPhone", scope: SyncScopeConfiguration(syncEntireLibrary: true), lastSyncAt: Date().addingTimeInterval(-3_600 * 26))
        let pad = SyncPeerRecord(peerID: "pad", displayName: "Living Room iPad", deviceModel: "iPad", scope: SyncScopeConfiguration(syncEntireLibrary: true), lastSyncAt: Date().addingTimeInterval(-3_600 * 3))
        let sync = state.iPhoneSyncController
        sync.pairedPeers = [phone, pad]; sync.selectedPeerID = "phone"; sync.isServerRunning = true; sync.syncPort = 52100
        sync.telemetry = MacSyncTelemetry(activePeerID: "phone", activePeerName: "My iPhone", isSyncing: true, bytesPerSecond: 51_000_000, currentTrackTitle: "Moon Over Kanazawa", completedTracks: 214, totalTracks: 318, connectedPeerIDs: ["phone", "pad"], lastActivityAt: Date())
        for id in ["phone", "pad"] { sync.scopeSummaryByPeerID[id] = SyncScopeResponseMessage(scope: phone.scope, matchedTrackCount: 318, estimatedTransferBytes: 24_090_000_000) }

        let companion = PairedDeviceDescriptor(name: "My iPhone", kind: .iphoneCompanion, isConnected: true)
        state.pairedDevices = [companion]
        let dac = AudioDeviceInfo(deviceID: 9_001, uid: "usb-dac", name: "USB DAC", transportType: .usb, nominalSampleRate: 96_000, supportedSampleRates: [44_100, 48_000, 96_000, 192_000], supportsHogMode: true, isDefault: true)
        for shot in shots where env["SHOT"] == nil || env["SHOT"] == shot["name"] as? String {
            let name = shot["name"] as? String ?? "shot"
            state.outputDevices = [dac]; state.activeOutputDevice = dac
            if shot["segment"] != nil { setenv("SHOT_RACK", "1", 1) } else { unsetenv("SHOT_RACK") }
            if let c = shot["composer"] as? String { setenv("SHOT_COMPOSER", c, 1) }
            let w = CGFloat(shot["w"] as? Double ?? 1240), h = CGFloat(shot["h"] as? Double ?? 800), scale = CGFloat(shot["scale"] as? Double ?? 3)
            let dark = shot["dark"] as? Bool ?? false
            state.preferences.studioAppearance = try patched(StudioAppearancePreferences.default, shot["look"])
            state.preferences.tagWritePolicy = (shot["writing"] as? Bool ?? false) ? .canWriteTags : .neverModifyFiles
            if let t = shot["track"] as? String, let tr = state.allTracks.first(where: { $0.title == t }) {
                state.currentTrack = tr
                state.playbackProgress.durationSeconds = tr.durationSeconds
                state.playbackProgress.currentWaveform = (0..<600).map { i in let x = Float(i); return min(1, 0.42 + 0.22 * abs(sin(x * 0.071)) + 0.2 * abs(sin(x * 0.53 + 1)) * abs(cos(x * 0.013)) + 0.12 * abs(sin(x * 1.7))) }
                state.signalPath = SignalPathInfo(
                    badge: .bitPerfect, sourceSummary: "FLAC 24-bit / 96 kHz", outputSummary: "USB DAC · 24-bit / 96 kHz", isResampling: false, isExclusiveMode: true, isDoPActive: false,
                    nodes: [SignalPathNode(stage: String(localized: "Source"), title: "FLAC", detail: "24-bit / 96 kHz · \(String(localized: "Stereo"))"), SignalPathNode(stage: String(localized: "Decoder"), title: "FLAC → PCM", detail: "24-bit / 96 kHz"), SignalPathNode(stage: String(localized: "Output"), title: "USB DAC", detail: "24-bit / 96 kHz")])
            }
            if let names = shot["select"] as? [String] { state.selectedTrackIDs = Set(state.allTracks.filter { names.contains($0.album) }.map(\.id)) } else if let t = shot["selectTitle"] as? String { state.selectedTrackIDs = Set(state.allTracks.filter { $0.title == t }.prefix(1).map(\.id)) } else { state.selectedTrackIDs = [] }
            if let g = shot["eq"] as? [Double] {
                state.setEqualizerMasterEnabled(true)
                let bands = [(55.0, 4.5, 0.8), (240.0, -3.2, 1.1), (1_150.0, 2.4, 0.9), (3_400.0, -2.6, 1.6), (9_500.0, 5.0, 0.7)].enumerated().map { i, b in
                    EQBand(id: UUID(uuidString: "00000000-0000-0000-0000-00000000000\(i)")!, frequencyHz: b.0, gainDb: b.1, q: b.2)
                }
                _ = state.commitRoutedEQEdit(preampDb: -4, graphicGainsDb: g, parametricBands: bands)
            }
            if shot["eq"] != nil {
                state.signalPath.badge = .enhanced
                state.signalPath.nodes.insert(SignalPathNode(stage: "DSP", title: String(localized: "Equalizer"), detail: String(localized: "64-bit Double-Precision Biquad EQ"), isLosslessStep: false), at: 2)
            }
            state.playbackStatus = .playing
            state.activeSheet = nil
            switch shot["go"] as? String {
            case "albums": state.destination = .albums
            case "eq": state.destination = .eqAndDSP
            case "devices": state.destination = .devices
            case "classical": state.destination = .classical
            case "import": state.destination = .importExport
            case "playlist": state.destination = state.manualPlaylists.first { $0.name == shot["playlist"] as? String }.map { .manualPlaylist($0.id) } ?? .allTracks
            default: state.destination = .allTracks
            }
            state.searchQuery = shot["search"] as? String ?? ""
            state.rightPanel = (shot["panel"] as? String).flatMap(RightPanelMode.init(rawValue:)) ?? .none
            state.showColumnBrowser = shot["browser"] as? Bool ?? false
            state.playbackProgress.currentTimeSeconds = 84
            state.sources = state.sources.map { var s = $0; s.isOnline = true; return s }
            let palette = SKTokens.palette(appearance: state.studioAppearance, dark: dark, seed: state.activeArtworkSeed, increaseContrast: false)
            let inner: AnyView
            switch shot["view"] as? String {
            case "signal": inner = AnyView(SignalPathPopoverView().background(dark ? Color.black : Color.white))
            case "wizard": inner = AnyView(ImportWizardSheet(initialStep: .options, initialSource: .appleMusic, initialFileURL: nil))
            default: inner = AnyView(MainWindowView())
            }
            let host = NSHostingView(rootView: AnyView(inner
                .environmentObject(state)
                .environment(\.skPalette, palette)
                .environment(\.skTextSize, state.preferences.textSize)
                .environment(\.skRowDensity, state.preferences.rowDensity)
                .environment(\.colorScheme, dark ? .dark : .light)
                .environment(\.controlActiveState, .key)
                .tint(palette.accentText)
                .frame(width: w, height: h)))
            host.sizingOptions = []; host.safeAreaRegions = []
            host.frame = NSRect(x: 0, y: 0, width: w, height: h)
            ScaledWindow.scale = scale
            let window = ScaledWindow(contentRect: host.frame, styleMask: [.titled, .closable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.titlebarAppearsTransparent = true
            window.titleVisibility = .hidden
            for b in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] { window.standardWindowButton(b)?.isHidden = true }
            window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            window.contentView = host
            window.layoutIfNeeded(); window.setContentSize(NSSize(width: w, height: h)); window.layoutIfNeeded()
            if let i = shot["segment"] as? Int {
                func segs(_ v: NSView) -> [NSSegmentedControl] { (v as? NSSegmentedControl).map { [$0] } ?? v.subviews.flatMap(segs) }
                try await Task.sleep(for: .milliseconds(600)); window.layoutIfNeeded()
                if let c = segs(host).last(where: { $0.segmentCount == 3 && $0.label(forSegment: 0) == (shot["segmentLabel"] as? String ?? "Grid") }) { c.selectedSegment = i; _ = c.sendAction(c.action, to: c.target) }
            }
            state.activeOutputDevice = dac
            for _ in 0..<(shot["settle"] as? Int ?? 34) { try await Task.sleep(for: .milliseconds(150)); window.layoutIfNeeded(); host.layoutSubtreeIfNeeded(); window.displayIfNeeded() }
            let bm = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(w * scale), pixelsHigh: Int(h * scale), bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
            bm.size = host.bounds.size
            host.cacheDisplay(in: host.bounds, to: bm)
            try XCTUnwrap(bm.representation(using: .png, properties: [:])).write(to: output.appendingPathComponent(name + ".png"))
            window.contentView = nil; window.close()
            print("SHOT", name, host.bounds.size)
        }
    }
}

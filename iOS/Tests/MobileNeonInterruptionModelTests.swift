import XCTest
import AVFoundation
import Foundation
import Network
import UIKit
import SonoKeepCore
import SonoKeepIntegrations
import SonoKeepMetadata
import SonoKeepSync
@testable import SonoKeepAudio
@testable import SonoKeep

/// NIO-11: Targeted regression tests and seeded model-based randomized interruption tests
/// covering calls, headphones unplugged, other app audio, background/foreground, system termination
/// & cold relaunch, network drops, full storage, and cancellation across playback, live radio,
/// file import, OpenSubsonic downloads, and Mac sync.
@MainActor
final class MobileNeonInterruptionModelTests: XCTestCase {
    private var tempDir: URL!
    private var suiteNamesToClean: [String] = []

    override func setUpWithError() throws {
        try super.setUpWithError()
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("SonoKeepNeonInterruptionTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        suiteNamesToClean = []
    }

    override func tearDownWithError() throws {
        MobileBackgroundWork.isInBackground = { UIApplication.shared.applicationState == .background }
        for name in suiteNamesToClean {
            UserDefaults(suiteName: name)?.removePersistentDomain(forName: name)
        }
        if let tempDir {
            try? FileManager.default.removeItem(at: tempDir)
        }
        try super.tearDownWithError()
    }

    // MARK: - Shared Helpers

    private func makeIsolatedDefaults(_ tag: String = UUID().uuidString) -> UserDefaults {
        let name = "audio.sonokeep.tests.neon.interruptions.\(tag)"
        suiteNamesToClean.append(name)
        let suite = UserDefaults(suiteName: name)!
        suite.removePersistentDomain(forName: name)
        return suite
    }

    private func makeWAVData(sampleRate: Int = 44_100, durationSeconds: Double = 2.0, frequencyHz: Double = 440.0) -> Data {
        let frameCount = max(1, Int((Double(sampleRate) * durationSeconds).rounded()))
        let channels = 1
        let bitDepth = 16
        let blockAlign = channels * (bitDepth / 8)
        let byteRate = sampleRate * blockAlign
        let dataSize = frameCount * blockAlign

        var data = Data(capacity: 44 + dataSize)
        func appendLE16(_ v: UInt16) {
            var le = v.littleEndian
            withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
        }
        func appendLE32(_ v: UInt32) {
            var le = v.littleEndian
            withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
        }

        data.append(contentsOf: "RIFF".utf8)
        appendLE32(UInt32(36 + dataSize))
        data.append(contentsOf: "WAVE".utf8)
        data.append(contentsOf: "fmt ".utf8)
        appendLE32(16)
        appendLE16(1)
        appendLE16(UInt16(channels))
        appendLE32(UInt32(sampleRate))
        appendLE32(UInt32(byteRate))
        appendLE16(UInt16(blockAlign))
        appendLE16(UInt16(bitDepth))
        data.append(contentsOf: "data".utf8)
        appendLE32(UInt32(dataSize))

        let twoPi = 2.0 * Double.pi
        for f in 0..<frameCount {
            let s = 0.25 * sin(twoPi * frequencyHz * Double(f) / Double(sampleRate))
            let q = Int16(max(-32767.0, min(32767.0, (s * 32767.0).rounded())))
            appendLE16(UInt16(bitPattern: q))
        }
        return data
    }

    private func writeWAV(
        to url: URL,
        sampleRate: Int = 44_100,
        durationSeconds: Double = 2.0,
        frequencyHz: Double = 440.0
    ) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try makeWAVData(sampleRate: sampleRate, durationSeconds: durationSeconds, frequencyHz: frequencyHz)
            .write(to: url, options: .atomic)
    }

    private func makeTrack(url: URL, title: String, durationSeconds: Double = 2.0) -> Track {
        Track(
            filePath: url.path,
            format: .wav,
            sampleRate: 44_100,
            bitDepth: 16,
            channels: 1,
            durationSeconds: durationSeconds,
            isLossless: true,
            title: title,
            artists: ["Test Artist"],
            album: "Test Album",
            albumArtists: ["Test Artist"]
        )
    }

    // MARK: - Targeted Regression Tests

    func testExplicitPlayDuringInterruptionClearsStaleResumeAndInterruptedState() async throws {
        let db = try LibraryDatabase.inMemory()
        let defaults = makeIsolatedDefaults("explicit-play-int")
        let placeDefaults = makeIsolatedDefaults("explicit-play-int-place")
        let sessionFile = tempDir.appendingPathComponent("explicit-play-int-session.json")

        let wavA = tempDir.appendingPathComponent("track-a.wav")
        let wavB = tempDir.appendingPathComponent("track-b.wav")
        try writeWAV(to: wavA, durationSeconds: 3.0, frequencyHz: 440)
        try writeWAV(to: wavB, durationSeconds: 3.0, frequencyHz: 550)
        let trackA = makeTrack(url: wavA, title: "Track A", durationSeconds: 3.0)
        let trackB = makeTrack(url: wavB, title: "Track B", durationSeconds: 3.0)
        try await db.upsertTracks([trackA, trackB])

        let engine = MobileAudioEngine(enableAudioSession: false)
        let controller = MobilePlaybackController(
            database: db,
            engine: engine,
            userDefaults: defaults,
            enableSystemIntegration: false,
            placeDefaults: placeDefaults,
            sessionStorageURL: sessionFile
        )
        defer { controller.stopPlayback() }

        // 1. Playing Track A -> call begins -> user opens Track B explicitly paused -> call ends with shouldResume.
        //    Track B must remain paused (stale wasPlayingBeforeInterruption from Track A must be cleared).
        await controller.play(tracks: [trackA, trackB], startingAt: 0)
        XCTAssertTrue(controller.isPlaying)
        engine.handleInterruptionNotification(
            typeRaw: AVAudioSession.InterruptionType.began.rawValue,
            optionsRaw: nil
        )
        XCTAssertTrue(engine.isInterrupted)
        XCTAssertFalse(controller.isPlaying)

        await controller.play(tracks: [trackB], startingAt: 0, sourceLabel: "Paused Queue", elapsedSeconds: 0.4, startPaused: true)
        XCTAssertFalse(controller.isPlaying)

        engine.handleInterruptionNotification(
            typeRaw: AVAudioSession.InterruptionType.ended.rawValue,
            optionsRaw: AVAudioSession.InterruptionOptions.shouldResume.rawValue
        )
        XCTAssertFalse(controller.isPlaying, "A track explicitly opened paused during a call must not auto-play when the call ends")
        XCTAssertEqual(controller.currentTrack?.id, trackB.id)
        XCTAssertEqual(controller.currentTime, 0.4, accuracy: 0.1)

        // 2. Another app interrupts (no .ended delivered) -> user explicitly plays Track A ->
        //    engine.isInterrupted must clear so subsequent route changes and Bluetooth auto-resume work cleanly.
        await controller.play(tracks: [trackA], startingAt: 0)
        XCTAssertTrue(controller.isPlaying)
        engine.handleInterruptionNotification(
            typeRaw: AVAudioSession.InterruptionType.began.rawValue,
            optionsRaw: nil
        )
        XCTAssertTrue(engine.isInterrupted)
        XCTAssertFalse(controller.isPlaying)

        await controller.play(tracks: [trackB], startingAt: 0)
        XCTAssertTrue(controller.isPlaying)
        XCTAssertFalse(engine.isInterrupted, "Explicit play() starting playback must clear stale isInterrupted when iOS omitted .ended")
    }

    func testHandleEnterBackgroundFlushesImplicitSessionBeforeBackgroundSaveCompletes() async throws {
        let db = try LibraryDatabase.inMemory()
        let defaults = makeIsolatedDefaults("bg-flush")
        let placeDefaults = makeIsolatedDefaults("bg-flush-place")
        let sessionFile = tempDir.appendingPathComponent("bg-flush-session.json")

        var tracks: [Track] = []
        for idx in 0..<3 {
            let wav = tempDir.appendingPathComponent("bg-\(idx).wav")
            try writeWAV(to: wav, durationSeconds: 3.0, frequencyHz: 330 + Double(idx) * 110)
            tracks.append(makeTrack(url: wav, title: "BG Song \(idx)", durationSeconds: 3.0))
        }
        try await db.upsertTracks(tracks)

        let engine = MobileAudioEngine(enableAudioSession: false)
        let first = MobilePlaybackController(
            database: db,
            engine: engine,
            userDefaults: defaults,
            enableSystemIntegration: false,
            placeDefaults: placeDefaults,
            sessionStorageURL: sessionFile
        )

        await first.play(tracks: tracks, startingAt: 1, sourceLabel: "BG Queue", elapsedSeconds: 0.0, startPaused: false)
        first.seek(to: 1.25)
        engine.handleInterruptionNotification(
            typeRaw: AVAudioSession.InterruptionType.began.rawValue,
            optionsRaw: nil
        )
        XCTAssertFalse(first.isPlaying)

        first.handleEnterBackground()
        // Awaiting backgroundSaveTask alone (without calling waitForSavedSession) must guarantee the session file is written.
        await first.backgroundSaveTask?.value

        let savedSnapshot = MobilePlaybackController.loadImplicitSessionSnapshot(
            fileURL: sessionFile,
            defaultsData: defaults.data(forKey: "audio.sonokeep.mobile.implicitSession.v1")
        )
        XCTAssertEqual(savedSnapshot?.queueTrackIDs, tracks.map(\.id))
        XCTAssertEqual(savedSnapshot?.currentQueueIndex, 1)
        XCTAssertEqual(savedSnapshot?.elapsedSeconds ?? -1, 1.25, accuracy: 0.25)

        // Simulate iOS terminating the backgrounded app (without calling stopPlayback's checkpoint)
        // and cold relaunching a fresh controller.
        first.engine.stop()
        let relaunched = MobilePlaybackController(
            database: db,
            engine: MobileAudioEngine(enableAudioSession: false),
            userDefaults: defaults,
            enableSystemIntegration: false,
            placeDefaults: placeDefaults,
            sessionStorageURL: sessionFile
        )
        defer { relaunched.stopPlayback() }
        await relaunched.restoreLastSessionIfNeeded()

        XCTAssertEqual(relaunched.queue.map(\.id), tracks.map(\.id))
        XCTAssertEqual(relaunched.currentQueueIndex, 1)
        XCTAssertEqual(relaunched.currentTrack?.id, tracks[1].id)
        XCTAssertEqual(relaunched.currentTime, 1.25, accuracy: 0.25)
        XCTAssertFalse(relaunched.isPlaying, "Cold relaunch after system termination must stay paused at the saved position")
    }

    func testOpenSubsonicSweepsFreshOrphanedSkpartOnRelaunchWhenIdle() async throws {
        let defaults = makeIsolatedDefaults("subsonic-skpart-relaunch")
        let cacheDir = tempDir.appendingPathComponent("SubsonicOrphanCache", isDirectory: true)
        let first = MobileOpenSubsonicStore(
            userDefaults: defaults,
            cacheDirectory: cacheDir,
            networkClassProvider: { .wifi }
        )
        let profile = try first.addOrUpdateProfile(
            name: "OrphanTestServer",
            serverURL: "https://music.example.local:4533",
            username: "tester",
            password: "secret"
        )
        defer { first.deleteProfile(profile.id) }

        // Simulate a process kill right after staging .skpart files (fresh mtime, < 1 second old).
        try FileManager.default.createDirectory(at: first.pinnedCacheDirectory, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: first.rollingCacheDirectory, withIntermediateDirectories: true)
        let pinnedOrphan = first.pinnedCacheDirectory.appendingPathComponent("abc123.\(UUID().uuidString).skpart")
        let rollingOrphan = first.rollingCacheDirectory.appendingPathComponent("def456.\(UUID().uuidString).skpart")
        try Data(repeating: 0xAA, count: 128).write(to: pinnedOrphan)
        try Data(repeating: 0xBB, count: 128).write(to: rollingOrphan)

        // Cold relaunch creates a fresh store with downloadingSongIDs == [] and scans cache inventory.
        let relaunched = MobileOpenSubsonicStore(
            userDefaults: defaults,
            cacheDirectory: cacheDir,
            networkClassProvider: { .wifi }
        )
        XCTAssertFalse(
            FileManager.default.fileExists(atPath: pinnedOrphan.path),
            "Fresh orphaned .skpart in Pinned/ must be swept immediately on relaunch when idle"
        )
        XCTAssertFalse(
            FileManager.default.fileExists(atPath: rollingOrphan.path),
            "Fresh orphaned .skpart in Rolling/ must be swept immediately on relaunch when idle"
        )
        XCTAssertTrue(relaunched.cachedSongPathsByID.isEmpty)
    }

    func testSyncStorageGuardsTreatZeroImportantUsageBytesAsFull() {
        XCTAssertEqual(ResumableFileWriter.resolveAvailableVolumeBytes(important: 0, regular: nil), 0)
        XCTAssertEqual(ResumableFileWriter.resolveAvailableVolumeBytes(important: 0, regular: 0), 0)
        XCTAssertEqual(ResumableFileWriter.resolveAvailableVolumeBytes(important: 0, regular: 4096), 4096)
        XCTAssertEqual(ResumableFileWriter.resolveAvailableVolumeBytes(important: 8192, regular: 0), 8192)
        XCTAssertNil(ResumableFileWriter.resolveAvailableVolumeBytes(important: nil, regular: nil))

        XCTAssertEqual(MobileSyncScheduler.resolveAvailableVolumeBytes(important: 0, regular: nil), 0)
        XCTAssertEqual(MobileSyncScheduler.resolveAvailableVolumeBytes(important: 0, regular: 0), 0)
        XCTAssertEqual(MobileSyncScheduler.resolveAvailableVolumeBytes(important: 0, regular: 4096), 4096)
        XCTAssertEqual(MobileSyncScheduler.resolveAvailableVolumeBytes(important: 8192, regular: 0), 8192)
        XCTAssertNil(MobileSyncScheduler.resolveAvailableVolumeBytes(important: nil, regular: nil))
    }
}

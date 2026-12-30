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
        InterruptionStubURLProtocol.reset()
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

    // MARK: - Suite 1A: Seeded Randomized Playback Interruption State Machine

    private struct PlaybackReferenceModel {
        var queueIDs: [UUID]
        var index: Int
        var isPlaying: Bool
        var inCall: Bool
        var resumeAfterCall: Bool
        var outputLeftDuringCall: Bool
        var routeKind: AudioOutputRouteKind
        var inBackground: Bool
        var anchorPosition: Double
        var anchorWallTime: Date
    }

    func testSeededRandomizedPlaybackInterruptionStateMachine() async throws {
        let seeds: [UInt64] = [0x504C_4159_0001, 0x504C_4159_0002, 0x504C_4159_0003]
        let stepsPerSeed = 80
        // On a simulator that stood still for some seconds a song of ten ended by itself.
        let trackDuration = 45.0

        // Create a shared 6-track WAV catalog on disk once for all seeds.
        var catalog: [Track] = []
        for idx in 0..<6 {
            let wav = tempDir.appendingPathComponent("model-track-\(idx).wav")
            try writeWAV(to: wav, sampleRate: 44_100, durationSeconds: trackDuration, frequencyHz: 260 + Double(idx) * 65)
            catalog.append(makeTrack(url: wav, title: "Model Track \(idx)", durationSeconds: trackDuration))
        }

        for seed in seeds {
            var rng = SplitMix64(seed: seed)
            let db = try LibraryDatabase.inMemory()
            try await db.upsertTracks(catalog)
            let defaults = makeIsolatedDefaults("pb-model-\(seed)")
            let placeDefaults = makeIsolatedDefaults("pb-model-place-\(seed)")
            let sessionFile = tempDir.appendingPathComponent("pb-model-\(seed).json")

            func makeController() -> MobilePlaybackController {
                MobilePlaybackController(
                    database: db,
                    engine: MobileAudioEngine(enableAudioSession: false),
                    userDefaults: defaults,
                    enableSystemIntegration: false,
                    placeDefaults: placeDefaults,
                    sessionStorageURL: sessionFile
                )
            }

            var controller = makeController()
            defer { controller.engine.stop() }

            let initialQueue = Array(catalog.prefix(4))
            await controller.play(tracks: initialQueue, startingAt: 1, sourceLabel: "Model Queue", elapsedSeconds: 1.0, startPaused: false)
            controller.engine.applyDetectedRoute(kind: .wiredHeadphones, name: "Wired Headphones", forceNotify: true)

            var model = PlaybackReferenceModel(
                queueIDs: initialQueue.map(\.id),
                index: 1,
                isPlaying: true,
                inCall: false,
                resumeAfterCall: false,
                outputLeftDuringCall: false,
                routeKind: .wiredHeadphones,
                inBackground: false,
                anchorPosition: 1.0,
                anchorWallTime: Date()
            )

            func assertMatchesModel(step: Int, action: String) {
                let ctx = "seed=\(seed) step=\(step) action=\(action)"
                XCTAssertEqual(controller.queue.map(\.id), model.queueIDs, "Queue mismatch (\(ctx))")
                XCTAssertEqual(controller.currentQueueIndex, model.index, "Queue index mismatch (\(ctx))")
                XCTAssertEqual(controller.currentTrack?.id, model.queueIDs[model.index], "Current song mismatch (\(ctx))")
                XCTAssertEqual(controller.isPlaying, model.isPlaying, "isPlaying mismatch (\(ctx))")
                XCTAssertEqual(controller.engine.isInterrupted, model.inCall, "isInterrupted mismatch (\(ctx))")

                let wallElapsed = model.isPlaying ? max(0.0, Date().timeIntervalSince(model.anchorWallTime)) : 0.0
                let low = max(0.0, model.anchorPosition - 0.45)
                let high = min(trackDuration + 0.5, model.anchorPosition + wallElapsed + 0.75)
                XCTAssertGreaterThanOrEqual(
                    controller.currentTime, low,
                    "Position unexpectedly jumped backwards (\(controller.currentTime) < \(low)) (\(ctx))"
                )
                XCTAssertLessThanOrEqual(
                    controller.currentTime, high,
                    "Position unexpectedly jumped forwards (\(controller.currentTime) > \(high)) (\(ctx))"
                )
            }

            assertMatchesModel(step: -1, action: "init")

            for step in 0..<stepsPerSeed {
                let roll = rng.nextInt(upperBound: 100)
                let actionName: String

                if roll < 8 {
                    // Resume playback (including async reload when stopped at end of queue)
                    actionName = "resume"
                    if !model.isPlaying {
                        let wasStopped = (controller.playbackStatus == .stopped || controller.engine.status == .stopped)
                        controller.resumePlayback()
                        if wasStopped {
                            for _ in 0..<2_000 where !controller.isPlaying || controller.engine.status != .playing {
                                try await Task.sleep(for: .milliseconds(10))
                            }
                        }
                        model.isPlaying = true
                        model.inCall = false
                        model.resumeAfterCall = false
                        model.outputLeftDuringCall = false
                        model.anchorPosition = controller.currentTime
                        model.anchorWallTime = Date()
                    }
                } else if roll < 16 {
                    // Manual pause
                    actionName = "pause"
                    let prePausePos = controller.currentTime
                    controller.pausePlayback()
                    model.isPlaying = false
                    model.resumeAfterCall = false
                    model.anchorPosition = prePausePos
                    model.anchorWallTime = Date()
                } else if roll < 26 {
                    // Seek within safe interior [0.5, 4.2] so audio never hits EOF during test
                    let target = 0.5 + Double(rng.nextInt(upperBound: 38)) * 0.1
                    actionName = "seek(\(String(format: "%.1f", target)))"
                    controller.seek(to: target)
                    model.anchorPosition = target
                    model.anchorWallTime = Date()
                } else if roll < 34 {
                    // Next track (stay within bounds or stop at end)
                    actionName = "nextTrack"
                    if model.index + 1 < model.queueIDs.count {
                        await controller.nextTrack()
                        model.index += 1
                        model.isPlaying = true
                        model.inCall = false
                        model.resumeAfterCall = false
                        model.outputLeftDuringCall = false
                        model.anchorPosition = 0.0
                        model.anchorWallTime = Date()
                    } else {
                        await controller.nextTrack()
                        model.isPlaying = false
                        model.resumeAfterCall = false
                        model.outputLeftDuringCall = false
                        model.anchorPosition = 0.0
                        model.anchorWallTime = Date()
                    }
                } else if roll < 41 {
                    // Previous track
                    actionName = "prevTrack"
                    let restartsCurrent = controller.currentTime > controller.previousTrackRestartThresholdSeconds
                    await controller.previousTrack()
                    if restartsCurrent || model.index == 0 {
                        model.anchorPosition = 0.0
                        model.anchorWallTime = Date()
                    } else {
                        model.index -= 1
                        model.isPlaying = true
                        model.inCall = false
                        model.resumeAfterCall = false
                        model.outputLeftDuringCall = false
                        model.anchorPosition = 0.0
                        model.anchorWallTime = Date()
                    }
                } else if roll < 48 {
                    // Add track to queue (enqueueNext or enqueueLast)
                    let pick = catalog[rng.nextInt(upperBound: catalog.count)]
                    if model.queueIDs.count < 10 {
                        if rng.nextBool() {
                            actionName = "enqueueNext"
                            controller.enqueueNext([pick])
                            model.queueIDs.insert(pick.id, at: min(model.queueIDs.count, model.index + 1))
                        } else {
                            actionName = "enqueueLast"
                            controller.enqueueLast([pick])
                            model.queueIDs.append(pick.id)
                        }
                    } else {
                        actionName = "enqueueSkippedAtCap"
                    }
                } else if roll < 54 {
                    // Remove a non-playing track from queue (before or after currentQueueIndex)
                    if model.queueIDs.count > 1 {
                        var candidate = rng.nextInt(upperBound: model.queueIDs.count)
                        if candidate == model.index {
                            candidate = (candidate + 1) % model.queueIDs.count
                        }
                        actionName = "removeQueueItem(\(candidate))"
                        controller.removeQueueItem(at: IndexSet(integer: candidate))
                        model.queueIDs.remove(at: candidate)
                        if candidate < model.index {
                            model.index -= 1
                        }
                    } else {
                        actionName = "removeSkippedSingle"
                    }
                } else if roll < 64 {
                    // Phone call begins (including nested calls!)
                    actionName = "callBegan"
                    let wasPlaying = model.isPlaying || (model.inCall && model.resumeAfterCall)
                    if !model.inCall {
                        model.outputLeftDuringCall = false
                    }
                    let posBefore = controller.currentTime
                    controller.engine.handleInterruptionNotification(
                        typeRaw: AVAudioSession.InterruptionType.began.rawValue,
                        optionsRaw: nil
                    )
                    model.inCall = true
                    model.isPlaying = false
                    model.resumeAfterCall = wasPlaying
                    model.anchorPosition = posBefore
                    model.anchorWallTime = Date()
                } else if roll < 74 {
                    // Phone call ends (with shouldResume = true or false)
                    let shouldResume = rng.nextBool()
                    actionName = "callEnded(shouldResume:\(shouldResume))"
                    let isOnSpeakerNow = model.outputLeftDuringCall && model.routeKind == .speaker
                    let goesOn = model.resumeAfterCall && shouldResume && !isOnSpeakerNow
                    let optionsRaw: UInt = shouldResume ? AVAudioSession.InterruptionOptions.shouldResume.rawValue : 0
                    controller.engine.handleInterruptionNotification(
                        typeRaw: AVAudioSession.InterruptionType.ended.rawValue,
                        optionsRaw: optionsRaw
                    )
                    model.resumeAfterCall = false
                    model.outputLeftDuringCall = false
                    model.inCall = false
                    if goesOn && !model.isPlaying {
                        model.isPlaying = true
                        model.anchorPosition = controller.currentTime
                        model.anchorWallTime = Date()
                    }
                } else if roll < 81 {
                    // Headphones unplugged (.oldDeviceUnavailable -> falls back to speaker)
                    actionName = "headphonesUnplugged"
                    let posBefore = controller.currentTime
                    controller.engine.handleRouteChangeNotification(
                        reasonRaw: AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue
                    )
                    controller.engine.applyDetectedRoute(kind: .speaker, name: "iPhone Speaker", forceNotify: true)
                    if model.inCall {
                        model.outputLeftDuringCall = true
                    }
                    if model.isPlaying {
                        model.isPlaying = false
                        model.resumeAfterCall = false
                    }
                    model.routeKind = .speaker
                    model.anchorPosition = posBefore
                    model.anchorWallTime = Date()
                } else if roll < 85 {
                    // Wired headphones plugged back in (never auto-resumes)
                    actionName = "headphonesPluggedIn"
                    controller.engine.applyDetectedRoute(kind: .wiredHeadphones, name: "Wired Headphones", forceNotify: true)
                    model.routeKind = .wiredHeadphones
                } else if roll < 90 {
                    // Another app plays audio (non-resuming interruption + silenceSecondaryAudioHintNotification)
                    actionName = "otherAppStartsPlaying"
                    let posBefore = controller.currentTime
                    NotificationCenter.default.post(
                        name: AVAudioSession.silenceSecondaryAudioHintNotification,
                        object: AVAudioSession.sharedInstance(),
                        userInfo: [
                            AVAudioSessionSilenceSecondaryAudioHintTypeKey:
                                AVAudioSession.SilenceSecondaryAudioHintType.begin.rawValue
                        ]
                    )
                    controller.engine.handleInterruptionNotification(
                        typeRaw: AVAudioSession.InterruptionType.began.rawValue,
                        optionsRaw: nil
                    )
                    controller.engine.handleInterruptionNotification(
                        typeRaw: AVAudioSession.InterruptionType.ended.rawValue,
                        optionsRaw: 0
                    )
                    model.isPlaying = false
                    model.inCall = false
                    model.resumeAfterCall = false
                    model.outputLeftDuringCall = false
                    model.anchorPosition = posBefore
                    model.anchorWallTime = Date()
                } else if roll < 94 {
                    // Background / foreground transition
                    if !model.inBackground {
                        actionName = "enterBackground"
                        controller.handleEnterBackground()
                        await controller.backgroundSaveTask?.value
                        model.inBackground = true
                    } else {
                        actionName = "enterForeground"
                        controller.handleEnterForeground()
                        model.inBackground = false
                    }
                } else {
                    // System terminates app and cold relaunches fresh MobilePlaybackController
                    actionName = "systemTerminatesAndRelaunchesApp"
                    // Capture position at checkpoint moment and flush via background save task.
                    let savedPos = controller.currentTime
                    controller.handleEnterBackground()
                    await controller.backgroundSaveTask?.value

                    // True SIGKILL simulation: stop audio engine without calling stopPlayback().
                    controller.engine.stop()

                    controller = makeController()
                    await controller.restoreLastSessionIfNeeded()
                    controller.engine.applyDetectedRoute(kind: model.routeKind, name: model.routeKind.displayName, forceNotify: true)

                    model.isPlaying = false
                    model.inCall = false
                    model.resumeAfterCall = false
                    model.outputLeftDuringCall = false
                    model.inBackground = false
                    model.anchorPosition = savedPos
                    model.anchorWallTime = Date()
                }

                assertMatchesModel(step: step, action: actionName)
            }

            controller.engine.stop()
        }
    }

    // MARK: - Suite 1B: Seeded Randomized Live Radio Interruption State Machine

    private struct RadioReferenceModel {
        var activeStationID: UUID?
        var pausedStationID: UUID?
        var isInterrupted: Bool
        var wasInterrupted: Bool
        var outputLeftDuringInterruption: Bool
        var isOnSpeaker: Bool
        var isInBackground: Bool

        var isOn: Bool { activeStationID != nil }
        var systemStationID: UUID? { activeStationID ?? pausedStationID }
    }

    func testSeededRandomizedRadioInterruptionStateMachine() {
        let seeds: [UInt64] = [0x5241_4449_0001, 0x5241_4449_0002, 0x5241_4449_0003]
        let stepsPerSeed = 80

        let stations = [
            InternetRadioStation(name: "Radio One", streamURL: "https://example.invalid/one.mp3"),
            InternetRadioStation(name: "Radio Two", streamURL: "https://example.invalid/two.mp3")
        ]

        for seed in seeds {
            var rng = SplitMix64(seed: seed)
            let store = MobileRadioStore(userDefaults: makeIsolatedDefaults("radio-model-\(seed)"))
            defer { store.stop() }

            var model = RadioReferenceModel(
                activeStationID: nil,
                pausedStationID: nil,
                isInterrupted: false,
                wasInterrupted: false,
                outputLeftDuringInterruption: false,
                isOnSpeaker: false,
                isInBackground: false
            )
            let speakerBox = InterruptionLockedBox<Bool>(false)
            store.isBuiltInSpeakerRoute = { speakerBox.get() }

            func assertRadioMatches(step: Int, action: String) {
                let ctx = "radio seed=\(seed) step=\(step) action=\(action)"
                XCTAssertEqual(store.player.activeStation?.id, model.activeStationID, "activeStation mismatch (\(ctx))")
                XCTAssertEqual(store.player.pausedStation?.id, model.pausedStationID, "pausedStation mismatch (\(ctx))")
                XCTAssertEqual(store.isOn, model.isOn, "isOn mismatch (\(ctx))")
            }

            for step in 0..<stepsPerSeed {
                let roll = rng.nextInt(upperBound: 100)
                let action: String

                if roll < 16 {
                    // User starts a station
                    let station = stations[rng.nextInt(upperBound: stations.count)]
                    action = "play(\(station.name))"
                    store.play(station: station)
                    model.activeStationID = station.id
                    model.pausedStationID = nil
                    model.isInterrupted = false
                    model.wasInterrupted = false
                    model.outputLeftDuringInterruption = false
                } else if roll < 26 {
                    // User stops radio completely
                    action = "stop"
                    store.stop()
                    model.activeStationID = nil
                    model.pausedStationID = nil
                    model.isInterrupted = false
                    model.wasInterrupted = false
                    model.outputLeftDuringInterruption = false
                } else if roll < 38 {
                    // Remote / system Play or Pause or Toggle
                    let sub = rng.nextInt(upperBound: 3)
                    if sub == 0 {
                        action = "answer(.play)"
                        let handled = store.answer(.play)
                        XCTAssertEqual(handled, model.systemStationID != nil)
                        if let sysID = model.systemStationID {
                            model.isInterrupted = false
                            model.wasInterrupted = false
                            model.outputLeftDuringInterruption = false
                            if !model.isOn {
                                model.activeStationID = sysID
                                model.pausedStationID = nil
                            }
                        }
                    } else if sub == 1 {
                        action = "answer(.pause)"
                        let handled = store.answer(.pause)
                        XCTAssertEqual(handled, model.systemStationID != nil)
                        if let sysID = model.systemStationID {
                            model.wasInterrupted = false
                            model.activeStationID = nil
                            model.pausedStationID = sysID
                        }
                    } else {
                        action = "answer(.toggle)"
                        let handled = store.answer(.toggle)
                        XCTAssertEqual(handled, model.systemStationID != nil)
                        if let sysID = model.systemStationID {
                            if model.isOn {
                                model.wasInterrupted = false
                                model.activeStationID = nil
                                model.pausedStationID = sysID
                            } else {
                                model.isInterrupted = false
                                model.wasInterrupted = false
                                model.outputLeftDuringInterruption = false
                                model.activeStationID = sysID
                                model.pausedStationID = nil
                            }
                        }
                    }
                } else if roll < 56 {
                    // Phone call begins (including nested calls!)
                    action = "callBegan"
                    if !model.isInterrupted {
                        model.outputLeftDuringInterruption = false
                    }
                    model.isInterrupted = true
                    model.wasInterrupted = model.wasInterrupted || model.isOn
                    if let active = model.activeStationID {
                        model.activeStationID = nil
                        model.pausedStationID = active
                    }
                    store.handleInterruption(
                        type: AVAudioSession.InterruptionType.began.rawValue,
                        options: nil
                    )
                } else if roll < 74 {
                    // Phone call ends (shouldResume true/false)
                    let shouldResume = rng.nextBool()
                    action = "callEnded(shouldResume:\(shouldResume))"
                    let isOnSpeakerNow = model.outputLeftDuringInterruption && model.isOnSpeaker
                    let shouldRestart = model.wasInterrupted && shouldResume && !isOnSpeakerNow && !model.isOn
                    model.wasInterrupted = false
                    model.isInterrupted = false
                    model.outputLeftDuringInterruption = false
                    if shouldRestart, let sysID = model.systemStationID {
                        model.activeStationID = sysID
                        model.pausedStationID = nil
                    }
                    store.handleInterruption(
                        type: AVAudioSession.InterruptionType.ended.rawValue,
                        options: shouldResume ? AVAudioSession.InterruptionOptions.shouldResume.rawValue : 0
                    )
                } else if roll < 86 {
                    // Headphones unplugged -> switches to built-in speaker
                    action = "headphonesUnplugged"
                    model.isOnSpeaker = true
                    speakerBox.set(true)
                    if model.wasInterrupted || model.isInterrupted {
                        model.outputLeftDuringInterruption = true
                    }
                    if let active = model.activeStationID {
                        model.activeStationID = nil
                        model.pausedStationID = active
                    }
                    store.handleRouteChange(
                        reasonRaw: AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue
                    )
                } else if roll < 92 {
                    // Headphones plugged back in (output leaves speaker)
                    action = "headphonesPluggedIn"
                    model.isOnSpeaker = false
                    speakerBox.set(false)
                } else if roll < 96 {
                    // Other app plays (non-resuming interruption)
                    action = "otherAppStartsPlaying"
                    if let active = model.activeStationID {
                        model.activeStationID = nil
                        model.pausedStationID = active
                    }
                    model.isInterrupted = false
                    model.wasInterrupted = false
                    model.outputLeftDuringInterruption = false
                    store.handleInterruption(
                        type: AVAudioSession.InterruptionType.began.rawValue,
                        options: nil
                    )
                    store.handleInterruption(
                        type: AVAudioSession.InterruptionType.ended.rawValue,
                        options: 0
                    )
                } else {
                    // Background / foreground toggle (radio state must remain untouched)
                    model.isInBackground.toggle()
                    action = model.isInBackground ? "background" : "foreground"
                }

                assertRadioMatches(step: step, action: action)
            }
        }
    }

    // MARK: - Suite 2: Seeded Randomized Import + Server Download + Sync Failure & Half-File Model

    func testSeededRandomizedImportDownloadSyncInterruptionModel() async throws {
        let seeds: [UInt64] = [0x4649_4C45_0001, 0x4649_4C45_0002]
        let stepsPerSeed = 28

        for seed in seeds {
            var rng = SplitMix64(seed: seed)
            let seedRoot = tempDir.appendingPathComponent("FileModel-\(seed)", isDirectory: true)
            let musicDir = seedRoot.appendingPathComponent("Music", isDirectory: true)
            let artworkDir = seedRoot.appendingPathComponent("Artwork", isDirectory: true)
            let shareInboxDir = seedRoot.appendingPathComponent("ShareInbox", isDirectory: true)
            let stagingDir = seedRoot.appendingPathComponent("SyncStaging", isDirectory: true)
            let subsonicCacheDir = seedRoot.appendingPathComponent("SubsonicCache", isDirectory: true)
            let importSourceDir = seedRoot.appendingPathComponent("ImportSources", isDirectory: true)
            let bookmarksFile = seedRoot.appendingPathComponent("linked-folders.json")
            let dbURL = seedRoot.appendingPathComponent("library.sqlite")

            for dir in [musicDir, artworkDir, shareInboxDir, stagingDir, subsonicCacheDir, importSourceDir] {
                try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            }

            // 1. Prepare valid import WAV sources + 1 damaged file that must NEVER enter SQLite or Music/.
            var validImportURLs: [URL] = []
            var expectedImportBySHA: [String: Data] = [:]
            for idx in 0..<5 {
                let data = makeWAVData(sampleRate: 44_100, durationSeconds: 0.15, frequencyHz: 300 + Double(idx) * 70)
                let url = importSourceDir.appendingPathComponent("Import-\(idx).wav")
                try data.write(to: url, options: .atomic)
                validImportURLs.append(url)
                expectedImportBySHA[SyncSHA256.hashData(data)] = data
            }
            let corruptImportURL = importSourceDir.appendingPathComponent("CorruptHalf.wav")
            try Data("NOT_A_VALID_AUDIO_HEADER".utf8).write(to: corruptImportURL, options: .atomic)

            // 2. Prepare OpenSubsonic server catalog served by InterruptionStubURLProtocol.
            var subsonicSongs: [OpenSubsonicSong] = []
            var expectedSubsonicByID: [String: Data] = [:]
            for idx in 0..<5 {
                let songID = "sub-\(seed)-\(idx)"
                let data = makeWAVData(sampleRate: 44_100, durationSeconds: 0.12, frequencyHz: 500 + Double(idx) * 55)
                expectedSubsonicByID[songID] = data
                let json = #"{"id":"\#(songID)","title":"Server Song \#(idx)","artist":"Server Artist","album":"Server Album","duration":12,"suffix":"wav"}"#
                subsonicSongs.append(try JSONDecoder().decode(OpenSubsonicSong.self, from: Data(json.utf8)))
            }

            // 3. Prepare real loopback Sync server with 4 multi-chunk tracks (~48 KiB each = 3 chunks at 16 KiB).
            let mac = InterruptionMacHandler()
            var syncTracks: [Track] = []
            var expectedSyncBySHA: [String: Data] = [:]
            for idx in 0..<4 {
                let data = makeWAVData(sampleRate: 44_100, durationSeconds: 0.55, frequencyHz: 700 + Double(idx) * 80)
                let sha = SyncSHA256.hashData(data)
                let track = await mac.addTrack(title: "Sync Song \(idx)", format: .wav, data: data)
                syncTracks.append(track)
                expectedSyncBySHA[sha] = data
            }
            let allExpectedLibraryBySHA = expectedImportBySHA.merging(expectedSyncBySHA) { first, _ in first }

            let psk = Data(repeating: 0x2A, count: 32)
            let server = SyncServerListener(handler: mac, pskStore: InMemorySyncPSKStore(initial: ["phone": psk]))
            let serverPort = try await server.startSyncListener(advertiseBonjour: false)
            defer { Task { await server.stopAll() } }

            func openSyncSession() async throws -> SyncClientSession {
                let session = SyncClientSession(
                    endpoint: .hostPort(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: serverPort)!),
                    serverPeerID: mac.serverPeerID,
                    clientPeerID: "phone",
                    pskStore: InMemorySyncPSKStore(initial: [mac.serverPeerID: psk])
                )
                try await session.connect(timeoutSeconds: 10)
                return session
            }

            // Shared dynamic fault controls
            let storageFullBox = InterruptionLockedBox<Bool>(false)
            enum SubsonicFaultMode: Sendable { case healthy, networkLost, truncated, zeroByte }
            let subsonicFaultBox = InterruptionLockedBox<SubsonicFaultMode>(.healthy)
            let subsonicDataSnapshot = expectedSubsonicByID

            InterruptionStubURLProtocol.handler = { req in
                let mode = subsonicFaultBox.get()
                switch mode {
                case .networkLost:
                    return .failure(URLError(.networkConnectionLost))
                case .zeroByte:
                    let resp = HTTPURLResponse(
                        url: req.url!,
                        statusCode: 200,
                        httpVersion: "HTTP/1.1",
                        headerFields: ["Content-Type": "audio/wav"]
                    )!
                    return .success((resp, Data()))
                case .truncated:
                    let songID = URLComponents(url: req.url!, resolvingAgainstBaseURL: false)?
                        .queryItems?.first(where: { $0.name == "id" })?.value ?? ""
                    let full = subsonicDataSnapshot[songID] ?? Data(repeating: 0x42, count: 2048)
                    let resp = HTTPURLResponse(
                        url: req.url!,
                        statusCode: 200,
                        httpVersion: "HTTP/1.1",
                        headerFields: [
                            "Content-Type": "audio/wav",
                            "Content-Length": "\(full.count)"
                        ]
                    )!
                    return .success((resp, Data(full.prefix(max(1, full.count / 3)))))
                case .healthy:
                    let songID = URLComponents(url: req.url!, resolvingAgainstBaseURL: false)?
                        .queryItems?.first(where: { $0.name == "id" })?.value ?? ""
                    let full = subsonicDataSnapshot[songID] ?? Data()
                    let resp = HTTPURLResponse(
                        url: req.url!,
                        statusCode: 200,
                        httpVersion: "HTTP/1.1",
                        headerFields: [
                            "Content-Type": "audio/wav",
                            "Content-Length": "\(full.count)"
                        ]
                    )!
                    return .success((resp, full))
                }
            }

            let subsonicDefaults = makeIsolatedDefaults("subsonic-filemodel-\(seed)")
            var database = try LibraryDatabase(url: dbURL)
            var syncSession = try await openSyncSession()

            func makeImportManager(db: LibraryDatabase) -> MobileImportManager {
                let mgr = MobileImportManager(
                    database: db,
                    musicDirectoryURL: musicDir,
                    artworkCacheDirectoryURL: artworkDir,
                    shareInboxDirectoryURL: shareInboxDir,
                    linkedFoldersStore: LinkedFoldersStore(storageURL: bookmarksFile),
                    preferredWiFiPort: 0
                )
                mgr.availableBytesProviderForTesting = { _ in
                    storageFullBox.get() ? 0 : (4 * 1_073_741_824)
                }
                return mgr
            }

            func makeSubsonicStore() -> MobileOpenSubsonicStore {
                let cfg = URLSessionConfiguration.ephemeral
                cfg.protocolClasses = [InterruptionStubURLProtocol.self]
                let store = MobileOpenSubsonicStore(
                    userDefaults: subsonicDefaults,
                    cacheDirectory: subsonicCacheDir,
                    urlSession: URLSession(configuration: cfg),
                    networkClassProvider: { .wifi }
                )
                store.availableBytesProviderForTesting = { _ in
                    storageFullBox.get() ? 0 : (4 * 1_073_741_824)
                }
                return store
            }

            func makeScheduler(db: LibraryDatabase) -> MobileSyncScheduler {
                MobileSyncScheduler(
                    database: db,
                    musicDirectoryURL: musicDir,
                    stagingDirectoryURL: stagingDir,
                    artworkCacheDirectoryURL: artworkDir,
                    transportMode: .tcpPool(lanes: 1),
                    chunkSize: 16 * 1024,
                    safetyReserveBytes: 0,
                    availableBytesProvider: {
                        storageFullBox.get() ? 0 : (4 * 1_073_741_824)
                    }
                )
            }

            var importManager = makeImportManager(db: database)
            var subsonicStore = makeSubsonicStore()
            let profile = try subsonicStore.addOrUpdateProfile(
                name: "ModelSubsonic-\(seed)",
                serverURL: "https://music.example.local:4533",
                username: "tester",
                password: "secret"
            )
            var scheduler = makeScheduler(db: database)

            defer {
                subsonicStore.deleteProfile(profile.id)
                database.closeSynchronously()
                let finalSession = syncSession
                Task { await finalSession.disconnect() }
            }

            func assertNoHalfFilesAndDBIntegrity(stepLabel: String, requireEmptyStaging: Bool = false) async throws {
                let fm = FileManager.default

                // A. Music/ directory: ZERO .skpart, ZERO .sktmp, ZERO 0-byte or unknown/corrupt files.
                let musicItems = (try? fm.contentsOfDirectory(at: musicDir, includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey])) ?? []
                for file in musicItems {
                    guard (try? file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else { continue }
                    let name = file.lastPathComponent.lowercased()
                    XCTAssertFalse(name.hasSuffix(".skpart"), "Stranded .skpart in Music/ (\(stepLabel)): \(file.lastPathComponent)")
                    XCTAssertFalse(name.hasSuffix(".sktmp"), "Stranded .sktmp in Music/ (\(stepLabel)): \(file.lastPathComponent)")
                    let data = try Data(contentsOf: file)
                    XCTAssertGreaterThan(data.count, 0, "Zero-byte file in Music/ (\(stepLabel)): \(file.lastPathComponent)")
                    let sha = SyncSHA256.hashData(data)
                    XCTAssertNotNil(
                        allExpectedLibraryBySHA[sha],
                        "Corrupt or unexpected half file in Music/ (\(stepLabel)): \(file.lastPathComponent)"
                    )
                }

                // B. SyncStaging/ directory: every .skpart (if any) must be a valid byte prefix of its expected sync track.
                let stagingItems = (try? fm.contentsOfDirectory(at: stagingDir, includingPropertiesForKeys: [.isRegularFileKey])) ?? []
                if requireEmptyStaging {
                    let lingeringParts = stagingItems.filter { $0.pathExtension.lowercased() == "skpart" }
                    XCTAssertTrue(lingeringParts.isEmpty, "Lingering .skpart in SyncStaging/ after recovery (\(stepLabel)): \(lingeringParts)")
                } else {
                    for part in stagingItems where part.pathExtension.lowercased() == "skpart" {
                        guard (try? part.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else { continue }
                        let sha = part.deletingPathExtension().lastPathComponent
                        let partBytes = try Data(contentsOf: part)
                        if let expectedFull = expectedSyncBySHA[sha] {
                            XCTAssertLessThanOrEqual(partBytes.count, expectedFull.count, "Oversized .skpart (\(stepLabel))")
                            XCTAssertEqual(
                                partBytes,
                                Data(expectedFull.prefix(partBytes.count)),
                                "Corrupted .skpart prefix in SyncStaging/ (\(stepLabel))"
                            )
                        }
                    }
                }

                // C. OpenSubsonic cache directories: ZERO .skpart when idle, ZERO 0-byte, exact bytes for every cached song.
                for cacheSubdir in [subsonicStore.pinnedCacheDirectory, subsonicStore.rollingCacheDirectory] {
                    let items = (try? fm.contentsOfDirectory(at: cacheSubdir, includingPropertiesForKeys: [.isRegularFileKey])) ?? []
                    for file in items {
                        guard (try? file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else { continue }
                        let name = file.lastPathComponent.lowercased()
                        XCTAssertFalse(name.hasSuffix(".skpart"), "Stranded .skpart in OpenSubsonic cache (\(stepLabel)): \(file.lastPathComponent)")
                        if name == "catalog-snapshot.json" || name == "cache-manifest.json" { continue }
                        let data = try Data(contentsOf: file)
                        XCTAssertGreaterThan(data.count, 0, "Zero-byte file in OpenSubsonic cache (\(stepLabel))")
                    }
                }
                for (songID, path) in subsonicStore.cachedSongPathsByID {
                    let data = try Data(contentsOf: URL(fileURLWithPath: path))
                    XCTAssertEqual(
                        data,
                        expectedSubsonicByID[songID],
                        "Cached OpenSubsonic file bytes mismatch for \(songID) (\(stepLabel))"
                    )
                }

                // D. SQLite database: ZERO duplicates by contentSHA256, every row points to a complete valid file on disk.
                let rows = try await database.fetchAllTracks()
                var seenSHAs = Set<String>()
                for row in rows {
                    let sha = try XCTUnwrap(row.contentSHA256, "Track missing contentSHA256 (\(stepLabel))")
                    XCTAssertTrue(seenSHAs.insert(sha).inserted, "Duplicate contentSHA256 in SQLite (\(stepLabel)): \(sha)")
                    let expectedData = try XCTUnwrap(
                        allExpectedLibraryBySHA[sha],
                        "Unexpected or corrupt track indexed in SQLite (\(stepLabel)): \(row.title)"
                    )
                    XCTAssertTrue(fm.fileExists(atPath: row.filePath), "Indexed track missing file on disk (\(stepLabel)): \(row.filePath)")
                    let diskData = try Data(contentsOf: URL(fileURLWithPath: row.filePath))
                    XCTAssertEqual(diskData, expectedData, "Indexed track on-disk bytes mismatch (\(stepLabel)): \(row.title)")
                }
            }

            // Run seeded random failure steps across import, OpenSubsonic download, sync, and process restart.
            for step in 0..<stepsPerSeed {
                // Randomly toggle storage-full and network-drop faults.
                storageFullBox.set(rng.nextInt(upperBound: 100) < 35)
                let netRoll = rng.nextInt(upperBound: 100)
                if netRoll < 20 {
                    subsonicFaultBox.set(.networkLost)
                    await mac.cut(afterChunks: 0)
                } else if netRoll < 40 {
                    subsonicFaultBox.set(.truncated)
                    await mac.cut(afterChunks: 1)
                } else if netRoll < 50 {
                    subsonicFaultBox.set(.zeroByte)
                    await mac.cut(afterChunks: 2)
                } else {
                    subsonicFaultBox.set(.healthy)
                    await mac.cut(afterChunks: nil)
                }

                let actionRoll = rng.nextInt(upperBound: 100)
                let label: String

                if actionRoll < 28 {
                    // File import batch (mix valid songs + occasional damaged file)
                    let idxA = rng.nextInt(upperBound: validImportURLs.count)
                    let idxB = rng.nextInt(upperBound: validImportURLs.count)
                    var batch = [validImportURLs[idxA], validImportURLs[idxB]]
                    if rng.nextInt(upperBound: 3) == 0 {
                        batch.append(corruptImportURL)
                    }
                    label = "step\(step)-import(full:\(storageFullBox.get()))"
                    await importManager.importFileURLs(batch, linkFolderIfPossible: false)
                } else if actionRoll < 56 {
                    // OpenSubsonic offline download (including occasional immediate cancellation)
                    let song = subsonicSongs[rng.nextInt(upperBound: subsonicSongs.count)]
                    let pinned = rng.nextBool()
                    if rng.nextInt(upperBound: 5) == 0 {
                        label = "step\(step)-subsonicCancel"
                        let activeStore = subsonicStore
                        let task = Task { @MainActor in
                            _ = try? await activeStore.downloadSongForOffline(song, pinned: pinned)
                        }
                        task.cancel()
                        await task.value
                    } else {
                        label = "step\(step)-subsonicDownload(full:\(storageFullBox.get()),net:\(subsonicFaultBox.get()))"
                        _ = try? await subsonicStore.downloadSongForOffline(song, pinned: pinned)
                    }
                } else if actionRoll < 84 {
                    // Mac Sync transfer (random subset, mid-file chunk drops, storageFull, or task cancel)
                    let startIdx = rng.nextInt(upperBound: syncTracks.count)
                    let subset = [syncTracks[startIdx], syncTracks[(startIdx + 1) % syncTracks.count]]
                    let scope = SyncScopeConfiguration(syncEntireLibrary: true)
                    let shouldCancel = rng.nextInt(upperBound: 5) == 0
                    label = "step\(step)-sync(full:\(storageFullBox.get()),cancel:\(shouldCancel))"
                    let plan = try await scheduler.buildPlan(incomingTracks: subset, preferAAC256: false)
                    if shouldCancel {
                        let activeScheduler = scheduler
                        let activeSession = syncSession
                        let peerID = mac.serverPeerID
                        let task = Task {
                            _ = try? await activeScheduler.execute(plan: plan, session: activeSession, peerID: peerID, scope: scope)
                        }
                        task.cancel()
                        await task.value
                        // Reconnect fresh session after abrupt task cancellation
                        await syncSession.disconnect()
                        syncSession = try await openSyncSession()
                    } else {
                        _ = try? await scheduler.execute(plan: plan, session: syncSession, peerID: mac.serverPeerID, scope: scope)
                    }
                } else {
                    // Simulated abrupt process kill & cold restart with leftover temp artifacts
                    label = "step\(step)-processRestart"
                    // Inject a killed mid-copy .sktmp + note and a killed OpenSubsonic .skpart
                    let killedID = UUID()
                    let unsavedDir = shareInboxDir.deletingLastPathComponent().appendingPathComponent("UnsavedCopies", isDirectory: true)
                    let copies = UnsavedCopies(directory: unsavedDir)
                    _ = copies.begin(killedID)
                    try Data(repeating: 0xFF, count: 64).write(to: UnsavedCopies.temporaryCopy(killedID, in: musicDir))

                    try FileManager.default.createDirectory(at: subsonicStore.pinnedCacheDirectory, withIntermediateDirectories: true)
                    let killedPart = subsonicStore.pinnedCacheDirectory.appendingPathComponent("killed.\(UUID().uuidString).skpart")
                    try Data(repeating: 0xEE, count: 96).write(to: killedPart)

                    // Tear down and cold-restart all stores against the same SQLite DB & directories
                    database.closeSynchronously()
                    database = try LibraryDatabase(url: dbURL)
                    importManager = makeImportManager(db: database)
                    subsonicStore = makeSubsonicStore()
                    scheduler = makeScheduler(db: database)

                    // Startup recovery cleans half-copied .sktmp files (and relaunched subsonicStore swept killed .skpart).
                    await importManager.addCopiesLeftBehind()
                }

                try await assertNoHalfFilesAndDBIntegrity(stepLabel: label)
            }

            // Final Recovery Phase: free storage + restore network -> retry everything -> exact 0-loss / 0-duplicate convergence.
            storageFullBox.set(false)
            subsonicFaultBox.set(.healthy)
            await mac.cut(afterChunks: nil)

            await importManager.addCopiesLeftBehind()
            await importManager.importFileURLs(validImportURLs, linkFolderIfPossible: false)

            for song in subsonicSongs {
                _ = try await subsonicStore.downloadSongForOffline(song, pinned: true)
            }

            let finalPlan = try await scheduler.buildPlan(incomingTracks: syncTracks, preferAAC256: false)
            _ = try await scheduler.execute(
                plan: finalPlan,
                session: syncSession,
                peerID: mac.serverPeerID,
                scope: SyncScopeConfiguration(syncEntireLibrary: true)
            )

            try await assertNoHalfFilesAndDBIntegrity(stepLabel: "seed\(seed)-finalRecovery", requireEmptyStaging: true)

            let finalTracks = try await database.fetchAllTracks()
            let finalSHAs = Set(finalTracks.compactMap(\.contentSHA256))
            XCTAssertEqual(finalTracks.count, validImportURLs.count + syncTracks.count, "Zero lost songs and zero duplicates after recovery (seed=\(seed))")
            XCTAssertEqual(finalSHAs, Set(allExpectedLibraryBySHA.keys), "All imported and synced songs must converge cleanly (seed=\(seed))")

            for song in subsonicSongs {
                XCTAssertTrue(subsonicStore.isSongCachedOffline(song.id), "All OpenSubsonic songs must converge cached offline (seed=\(seed))")
            }
        }
    }
}

// MARK: - Deterministic PRNG & Isolated Test Helpers

private struct SplitMix64: Sendable {
    private var state: UInt64

    init(seed: UInt64) {
        self.state = seed
    }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }

    mutating func nextInt(upperBound: Int) -> Int {
        precondition(upperBound > 0)
        return Int(next() % UInt64(upperBound))
    }

    mutating func nextBool() -> Bool {
        (next() & 1) == 1
    }
}

private final class InterruptionLockedBox<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: T

    init(_ value: T) {
        self.value = value
    }

    func get() -> T {
        lock.withLock { value }
    }

    func set(_ newValue: T) {
        lock.withLock { value = newValue }
    }
}

private final class InterruptionStubURLProtocol: URLProtocol, @unchecked Sendable {
    private static let lock = NSLock()
    private static var _handler: (@Sendable (URLRequest) -> Result<(HTTPURLResponse, Data), Error>)?

    static var handler: (@Sendable (URLRequest) -> Result<(HTTPURLResponse, Data), Error>)? {
        get { lock.withLock { _handler } }
        set { lock.withLock { _handler = newValue } }
    }

    static func reset() {
        lock.withLock { _handler = nil }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let handler = Self.handler else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        switch handler(request) {
        case .success(let (resp, data)):
            client?.urlProtocol(self, didReceive: resp, cacheStoragePolicy: .notAllowed)
            if !data.isEmpty {
                client?.urlProtocol(self, didLoad: data)
            }
            client?.urlProtocolDidFinishLoading(self)
        case .failure(let error):
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}

private actor InterruptionMacHandler: SyncServerHandler {
    nonisolated let serverPeerID = "mac-interruption-test"
    nonisolated let serverDisplayName = "Test Mac"
    nonisolated let serverDeviceModel = "Mac"

    private var payloadsBySHA: [String: Data] = [:]
    private var chunksRemainingBeforeCut: Int?

    func addTrack(title: String, format: AudioFormat, data: Data) -> Track {
        let sha = SyncSHA256.hashData(data)
        payloadsBySHA[sha] = data
        var track = Track(
            id: UUID(),
            filePath: "/mac/\(title).\(format.defaultFileExtension)",
            fileSize: Int64(data.count),
            format: format,
            codecName: format.displayName,
            sampleRate: 44_100,
            bitDepth: 16,
            channels: 1,
            durationSeconds: 0.55,
            isLossless: format.isLossless,
            title: title,
            artists: ["Sync Artist"],
            album: "Sync Album",
            albumArtists: ["Sync Artist"]
        )
        track.contentSHA256 = sha
        track.fileHash = sha
        return track
    }

    func cut(afterChunks count: Int?) {
        chunksRemainingBeforeCut = count
    }

    func handleHello(_ hello: SyncHelloMessage, fromPeerID: String) async throws -> SyncHelloMessage {
        SyncHelloMessage(
            peerID: serverPeerID,
            displayName: serverDisplayName,
            deviceModel: serverDeviceModel,
            latestChangeSeq: 0
        )
    }

    func handleFileChunk(_ req: SyncFileChunkRequestMessage, fromPeerID: String) async throws -> SyncFileChunkResponseMessage {
        if let left = chunksRemainingBeforeCut {
            guard left > 0 else {
                throw SyncErrorMessage(code: .protocolViolation, message: "simulated network drop", retryable: true)
            }
            chunksRemainingBeforeCut = left - 1
        }
        guard let full = payloadsBySHA[req.contentSHA256] else {
            throw SyncErrorMessage(code: .fileNotFound, message: "missing file")
        }
        let start = Int(req.byteOffset)
        let chunk = start < full.count ? Data(full.dropFirst(start).prefix(req.maxLength)) : Data()
        return SyncFileChunkResponseMessage(
            meta: SyncFileChunkMeta(
                contentSHA256: req.contentSHA256,
                byteOffset: req.byteOffset,
                totalBytes: Int64(full.count),
                isEOF: Int(req.byteOffset) + chunk.count >= full.count,
                fileSHA256: SyncSHA256.hashData(full),
                isTranscodedAAC256: false,
                chunkSHA256: SyncSHA256.hashData(chunk)
            ),
            chunkData: chunk
        )
    }

    private func unsupported() -> SyncErrorMessage {
        SyncErrorMessage(code: .internalError, message: "not used in interruption test")
    }

    func handleScopeGet(_ req: SyncScopeGetMessage, fromPeerID: String) async throws -> SyncScopeResponseMessage { throw unsupported() }
    func handleScopeUpdate(_ req: SyncScopeUpdateMessage, fromPeerID: String) async throws -> SyncScopeResponseMessage { throw unsupported() }
    func handleChangeLog(_ req: SyncChangeLogRequestMessage, fromPeerID: String) async throws -> SyncChangeLogResponseMessage { throw unsupported() }
    func handleMutationPush(_ req: SyncMutationPushMessage, fromPeerID: String) async throws -> SyncMutationAckMessage { throw unsupported() }
    func handleArtwork(_ req: SyncArtworkRequestMessage, fromPeerID: String) async throws -> SyncArtworkResponseMessage { throw unsupported() }
}

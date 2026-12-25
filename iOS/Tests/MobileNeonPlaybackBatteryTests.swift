import XCTest
import AVFoundation
import UIKit
import os
import SonoKeepCore
import SonoKeepIntegrations
import SonoKeepMetadata
@testable import SonoKeepAudio
@testable import SonoKeep

@MainActor
final class MobileNeonPlaybackBatteryTests: XCTestCase {
    private var tempDir: URL!
    private var suiteNamesToClean: [String] = []

    override func setUpWithError() throws {
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("SonoKeepNeonPlaybackTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        suiteNamesToClean = []
    }

    override func tearDownWithError() throws {
        MobileBackgroundWork.isInBackground = { UIApplication.shared.applicationState == .background }
        WaveformAnalyzer.onDecoderLifecycleForTesting = nil
        for name in suiteNamesToClean {
            UserDefaults(suiteName: name)?.removePersistentDomain(forName: name)
        }
        if let tempDir {
            try? FileManager.default.removeItem(at: tempDir)
        }
    }

    // MARK: - Helpers

    private func makeIsolatedDefaults(_ tag: String = UUID().uuidString) -> UserDefaults {
        let name = "audio.sonokeep.tests.neon.\(tag)"
        suiteNamesToClean.append(name)
        let suite = UserDefaults(suiteName: name)!
        suite.removePersistentDomain(forName: name)
        return suite
    }

    private func writeWAV(to url: URL, sampleRate: Int = 48_000, durationSeconds: Double = 2.0) throws {
        let frameCount = max(1, Int((Double(sampleRate) * durationSeconds).rounded()))
        let channels = 2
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
            let s = 0.25 * sin(twoPi * 440.0 * Double(f) / Double(sampleRate))
            let q = Int16(max(-32767.0, min(32767.0, (s * 32767.0).rounded())))
            appendLE16(UInt16(bitPattern: q))
            appendLE16(UInt16(bitPattern: q))
        }
        try data.write(to: url)
    }

    private func makeTrack(url: URL, title: String, durationSeconds: Double = 2.0) -> Track {
        Track(
            filePath: url.path,
            format: .wav,
            sampleRate: 48_000,
            bitDepth: 16,
            channels: 2,
            durationSeconds: durationSeconds,
            title: title,
            artists: ["Test Artist"],
            album: "Test Album",
            albumArtists: ["Test Artist"]
        )
    }

    // MARK: - Commit 1: Isolated placeDefaults & File-Backed Implicit Session

    func testPlaceDefaultsIsolatedAndElapsedToRestoreMergesLegacyFallback() {
        let appGroupDefaults = makeIsolatedDefaults("group")
        let placeDefaults = makeIsolatedDefaults("place")
        let trackID = UUID()
        let savedAt = Date(timeIntervalSince1970: 2_000)
        let snapshot = MobileImplicitSessionSnapshot(
            queueTrackIDs: [trackID],
            currentQueueIndex: 0,
            elapsedSeconds: 10,
            isShuffleEnabled: false,
            repeatMode: .off,
            activeSavedQueueID: nil,
            queueSourceLabel: nil,
            updatedAt: savedAt
        )

        // Legacy fallback wins if nothing is in placeDefaults yet (upgrade path).
        MobilePlaybackController.notePosition(42, of: trackID, at: savedAt.addingTimeInterval(30), in: appGroupDefaults)
        XCTAssertEqual(
            MobilePlaybackController.elapsedToRestore(snapshot, in: placeDefaults, fallbackDefaults: appGroupDefaults),
            42
        )

        // Newer write in placeDefaults wins without touching appGroupDefaults.
        MobilePlaybackController.notePosition(95, of: trackID, at: savedAt.addingTimeInterval(90), in: placeDefaults)
        XCTAssertEqual(
            MobilePlaybackController.elapsedToRestore(snapshot, in: placeDefaults, fallbackDefaults: appGroupDefaults),
            95
        )
    }

    func testFileBackedImplicitSessionWritesOutsideUserDefaultsAndMigratesLegacy() async throws {
        let db = try LibraryDatabase.inMemory()
        let appGroupDefaults = makeIsolatedDefaults("session-group")
        let placeDefaults = makeIsolatedDefaults("session-place")
        let sessionFile = tempDir.appendingPathComponent("implicit-session.json", isDirectory: false)

        let wavURL = tempDir.appendingPathComponent("session-track.wav")
        try writeWAV(to: wavURL, durationSeconds: 2.0)
        let track = makeTrack(url: wavURL, title: "Session Song")
        try await db.upsertTracks([track])

        let first = MobilePlaybackController(
            database: db,
            engine: MobileAudioEngine(enableAudioSession: false),
            userDefaults: appGroupDefaults,
            enableSystemIntegration: false,
            placeDefaults: placeDefaults,
            sessionStorageURL: sessionFile
        )
        defer { first.stopPlayback() }
        XCTAssertTrue(first.placeDefaults !== appGroupDefaults)
        XCTAssertEqual(first.sessionStorageURL, sessionFile)

        // Seed legacy session key in UserDefaults to verify migration deletes it after file write.
        let legacyData = try JSONEncoder().encode(MobileImplicitSessionSnapshot(
            queueTrackIDs: [track.id],
            currentQueueIndex: 0,
            elapsedSeconds: 0.4,
            isShuffleEnabled: false,
            repeatMode: .off,
            activeSavedQueueID: nil,
            queueSourceLabel: "Legacy",
            updatedAt: Date()
        ))
        appGroupDefaults.set(legacyData, forKey: "audio.sonokeep.mobile.implicitSession.v1")

        await first.play(tracks: [track], startingAt: 0, sourceLabel: "File Session", elapsedSeconds: 0.5, startPaused: true)
        first.checkpointSession()
        await first.waitForSavedSession()

        XCTAssertTrue(FileManager.default.fileExists(atPath: sessionFile.path), "Session must be written to dedicated file")
        XCTAssertNil(appGroupDefaults.data(forKey: "audio.sonokeep.mobile.implicitSession.v1"), "Legacy UserDefaults session key must be removed once migrated")

        let restored = MobilePlaybackController(
            database: db,
            engine: MobileAudioEngine(enableAudioSession: false),
            userDefaults: appGroupDefaults,
            enableSystemIntegration: false,
            placeDefaults: placeDefaults,
            sessionStorageURL: sessionFile
        )
        defer { restored.stopPlayback() }
        await restored.restoreLastSessionIfNeeded()
        XCTAssertEqual(restored.queue.map(\.id), [track.id])
        XCTAssertEqual(restored.queueSourceLabel, "File Session")
        XCTAssertEqual(restored.currentTime, 0.5, accuracy: 0.05)

        // Clearing the queue removes the session file as well.
        restored.clearQueue()
        await restored.waitForSavedSession()
        XCTAssertFalse(FileManager.default.fileExists(atPath: sessionFile.path))
    }

    // MARK: - Commit 2: Internet Radio Unplug & Interruption State Machine

    func testRadioHeadphoneUnplugTearsDownActiveStreamAndKeepsPausedStation() {
        let store = MobileRadioStore(userDefaults: makeIsolatedDefaults("radio-unplug"))
        let station = InternetRadioStation(
            name: "Test Radio",
            streamURL: "https://example.invalid/stream.mp3"
        )
        store.player.play(station: station)
        XCTAssertEqual(store.player.activeStation?.id, station.id)

        store.handleRouteChange(reasonRaw: AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue)

        XCTAssertNil(store.player.activeStation, "Live stream must tear down on unplug so server EOF cannot trigger reconnect")
        XCTAssertEqual(store.player.pausedStation?.id, station.id, "Station remains resumable manually")
        XCTAssertFalse(store.player.isOn)
        store.stop()
    }

    func testRadioNestedInterruptionsPreserveResumeIntent() {
        let store = MobileRadioStore(userDefaults: makeIsolatedDefaults("radio-nested"))
        store.isBuiltInSpeakerRoute = { false }
        let station = InternetRadioStation(
            name: "Nested Radio",
            streamURL: "https://example.invalid/stream.mp3"
        )
        store.player.play(station: station)

        // First interruption pauses active stream cleanly.
        store.handleInterruption(type: AVAudioSession.InterruptionType.began.rawValue, options: nil)
        XCTAssertNil(store.player.activeStation)
        XCTAssertEqual(store.player.pausedStation?.id, station.id)

        // Second nested .began must NOT clear wasInterrupted even though player.isOn is now false.
        store.handleInterruption(type: AVAudioSession.InterruptionType.began.rawValue, options: nil)
        store.handleInterruption(
            type: AVAudioSession.InterruptionType.ended.rawValue,
            options: AVAudioSession.InterruptionOptions.shouldResume.rawValue
        )

        XCTAssertEqual(store.player.activeStation?.id, station.id, "Nested interruption must still resume on .shouldResume")
        store.stop()
    }

    func testRadioHeadphoneUnplugDuringCallSuppressesSpeakerResume() {
        let store = MobileRadioStore(userDefaults: makeIsolatedDefaults("radio-speaker"))
        store.isBuiltInSpeakerRoute = { true }
        let station = InternetRadioStation(
            name: "Quiet Office Radio",
            streamURL: "https://example.invalid/stream.mp3"
        )
        store.player.play(station: station)

        store.handleInterruption(type: AVAudioSession.InterruptionType.began.rawValue, options: nil)
        store.handleRouteChange(reasonRaw: AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue)
        store.handleInterruption(
            type: AVAudioSession.InterruptionType.ended.rawValue,
            options: AVAudioSession.InterruptionOptions.shouldResume.rawValue
        )

        XCTAssertNil(store.player.activeStation, "Must not resume onto built-in speaker after headphones unplugged during call")
        XCTAssertEqual(store.player.pausedStation?.id, station.id)
        store.stop()
    }

    func testRadioManualPauseDuringCallSuppressesAutoResume() {
        let store = MobileRadioStore(userDefaults: makeIsolatedDefaults("radio-manual-pause"))
        store.isBuiltInSpeakerRoute = { false }
        let station = InternetRadioStation(
            name: "Manual Pause Radio",
            streamURL: "https://example.invalid/stream.mp3"
        )
        store.player.play(station: station)

        store.handleInterruption(type: AVAudioSession.InterruptionType.began.rawValue, options: nil)
        XCTAssertTrue(store.answer(.pause))
        store.handleInterruption(
            type: AVAudioSession.InterruptionType.ended.rawValue,
            options: AVAudioSession.InterruptionOptions.shouldResume.rawValue
        )

        XCTAssertNil(store.player.activeStation, "Explicit pause during interruption must keep radio paused after call")
        store.stop()
    }

    // MARK: - Commit 3: Cold-Launch Background Mode & Background Waveform/Artwork Gating

    func testColdLaunchInBackgroundEntersBackgroundPlaybackModeImmediately() throws {
        let db = try LibraryDatabase.inMemory()
        let engine = MobileAudioEngine(enableAudioSession: false)
        MobileBackgroundWork.isInBackground = { true }

        let controller = MobilePlaybackController(
            database: db,
            engine: engine,
            userDefaults: makeIsolatedDefaults("cold-bg"),
            enableSystemIntegration: false,
            placeDefaults: makeIsolatedDefaults("cold-bg-place"),
            sessionStorageURL: tempDir.appendingPathComponent("cold-bg-session.json")
        )
        defer { controller.stopPlayback() }

        controller.syncInitialBackgroundStateIfNeeded()
        XCTAssertTrue(controller.isAppInBackground)
        XCTAssertTrue(engine.isBackgroundPlaybackMode)

        MobileBackgroundWork.isInBackground = { false }
        controller.handleEnterForeground()
        XCTAssertFalse(controller.isAppInBackground)
        XCTAssertFalse(engine.isBackgroundPlaybackMode)
    }

    func testBackgroundTrackChangeSkipsWaveformDecodeAndHydratesOnForeground() async throws {
        let db = try LibraryDatabase.inMemory()
        let wavURL = tempDir.appendingPathComponent("bg-waveform.wav")
        try writeWAV(to: wavURL, durationSeconds: 1.5)
        let track = makeTrack(url: wavURL, title: "Background Song", durationSeconds: 1.5)
        try await db.upsertTracks([track])

        let decodeCounter = OSAllocatedUnfairLock(initialState: 0)
        WaveformAnalyzer.onDecoderLifecycleForTesting = { starting, path in
            if starting && path == wavURL.path {
                decodeCounter.withLock { $0 += 1 }
            }
        }

        let controller = MobilePlaybackController(
            database: db,
            engine: MobileAudioEngine(enableAudioSession: false),
            userDefaults: makeIsolatedDefaults("bg-wave"),
            enableSystemIntegration: false
        )
        defer { controller.stopPlayback() }

        controller.handleEnterBackground()
        await controller.play(tracks: [track], startingAt: 0, sourceLabel: nil, elapsedSeconds: 0, startPaused: true)
        try? await Task.sleep(for: .milliseconds(250))

        XCTAssertEqual(decodeCounter.withLock { $0 }, 0, "Must not decode spectral waveform while screen is locked in background")
        XCTAssertNil(controller.waveform.loadedTrackID)
        XCTAssertNil(controller.currentArtworkImage)

        controller.handleEnterForeground()
        XCTAssertEqual(controller.waveform.loadedTrackID, track.id, "Foreground return must hydrate deferred waveform")
    }

    // MARK: - Commit 4: Paused Decode Loop Zero-Wakeup, Idle ABX Engine Pause & Loudness BGTask

    func testPausedDecodeLoopEmitsZeroWakeupsAndResumesCleanly() async throws {
        let wavURL = tempDir.appendingPathComponent("paused-wake.wav")
        try writeWAV(to: wavURL, durationSeconds: 6.0)
        let track = makeTrack(url: wavURL, title: "Paused Wake Song", durationSeconds: 6.0)

        let engine = MobileAudioEngine(enableAudioSession: false)
        defer { engine.stop() }
        try await engine.play(track: track, startPaused: true)

        // Allow initial ring fill to complete and enter paused wait.
        try? await Task.sleep(for: .milliseconds(200))
        let wakeupsBefore = engine.decodeLoopWaitWakeupsForTesting
        try? await Task.sleep(for: .milliseconds(900))
        let wakeupsAfter = engine.decodeLoopWaitWakeupsForTesting

        XCTAssertEqual(wakeupsAfter, wakeupsBefore, "Paused decode loop must not poll while ring buffer is full")

        // Resuming wakes the decode loop and advances playback cleanly.
        engine.resume()
        XCTAssertEqual(engine.status, .playing)
        let deadline = Date().addingTimeInterval(2.0)
        while engine.currentPlaybackTimeSeconds <= 0.01 && Date() < deadline {
            try? await Task.sleep(for: .milliseconds(25))
        }
        XCTAssertGreaterThan(engine.currentPlaybackTimeSeconds, 0.0, "Playback must advance after waking from indefinite paused wait")
    }

    func testPrivateAuditionNaturalCompletionPausesAudioEngine() async throws {
        let wavURL = tempDir.appendingPathComponent("short-abx.wav")
        try writeWAV(to: wavURL, durationSeconds: 0.15)
        let track = makeTrack(url: wavURL, title: "Short ABX Clip", durationSeconds: 0.15)

        let engine = MobileAudioEngine(enableAudioSession: false)
        defer { engine.stop() }

        var completed = false
        engine.onPrivateAuditionStreamCompleted = {
            completed = true
        }
        try await engine.play(track: track, startPaused: false, privateAudition: true)

        let completionDeadline = Date().addingTimeInterval(3.0)
        while !completed && Date() < completionDeadline {
            try? await Task.sleep(for: .milliseconds(25))
        }
        XCTAssertTrue(completed, "Short private audition clip should complete naturally")
        XCTAssertEqual(engine.status, .stopped)

        let pauseDeadline = Date().addingTimeInterval(1.5)
        while engine.isAudioEngineRunningForTesting && Date() < pauseDeadline {
            try? await Task.sleep(for: .milliseconds(25))
        }
        XCTAssertFalse(engine.isAudioEngineRunningForTesting, "AVAudioEngine must pause after natural private audition completion")
    }

    func testLoudnessBGTaskBatchExpirationCompletesOnceAndGuardsRescheduling() async {
        final class Recorder: @unchecked Sendable {
            private let lock = NSLock()
            var completions: [Bool] = []
            var rescheduleCount = 0
            var cancelCount = 0
            func recordComplete(_ ok: Bool) { lock.withLock { completions.append(ok) } }
            func recordReschedule() { lock.withLock { rescheduleCount += 1 } }
            func recordCancel() { lock.withLock { cancelCount += 1 } }
        }

        // 1. Expiration completes once with `false` and reschedules.
        let expRec = Recorder()
        let (expWork, expire) = MobileLoudnessBackgroundScanner.runBackgroundProcessingBatch(
            maxTracks: 150,
            scan: { _ in
                try? await Task.sleep(for: .seconds(5))
                return 3
            },
            cancelScan: { expRec.recordCancel() },
            hasMoreTracks: { true },
            scheduleNext: { expRec.recordReschedule() },
            complete: { expRec.recordComplete($0) }
        )
        expire()
        expire() // Idempotent second call must not double-complete.
        await expWork.value
        XCTAssertEqual(expRec.completions, [false])
        XCTAssertEqual(expRec.rescheduleCount, 1)

        // 2. Normal batch with scanned == 0 must NOT reschedule (prevents infinite nightly loops on corrupt/evicted files).
        let zeroRec = Recorder()
        let (zeroWork, _) = MobileLoudnessBackgroundScanner.runBackgroundProcessingBatch(
            maxTracks: 150,
            scan: { _ in 0 },
            cancelScan: {},
            hasMoreTracks: { true },
            scheduleNext: { zeroRec.recordReschedule() },
            complete: { zeroRec.recordComplete($0) }
        )
        await zeroWork.value
        XCTAssertEqual(zeroRec.completions, [true])
        XCTAssertEqual(zeroRec.rescheduleCount, 0)

        // 3. Normal batch with scanned > 0 and remaining tracks reschedules and completes with `true`.
        let moreRec = Recorder()
        let (moreWork, _) = MobileLoudnessBackgroundScanner.runBackgroundProcessingBatch(
            maxTracks: 150,
            scan: { _ in 150 },
            cancelScan: {},
            hasMoreTracks: { true },
            scheduleNext: { moreRec.recordReschedule() },
            complete: { moreRec.recordComplete($0) }
        )
        await moreWork.value
        XCTAssertEqual(moreRec.completions, [true])
        XCTAssertEqual(moreRec.rescheduleCount, 1)
    }
}

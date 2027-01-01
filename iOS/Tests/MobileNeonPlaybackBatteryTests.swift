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

    func testRestoreLastSessionPrefersNewerUserDefaultsOverStaleFile() async throws {
        let db = try LibraryDatabase.inMemory()
        let appGroupDefaults = makeIsolatedDefaults("session-fallback-group")
        let placeDefaults = makeIsolatedDefaults("session-fallback-place")
        let sessionFile = tempDir.appendingPathComponent("implicit-session-stale.json", isDirectory: false)

        let wavA = tempDir.appendingPathComponent("stale-a.wav")
        let wavB = tempDir.appendingPathComponent("fresh-b.wav")
        try writeWAV(to: wavA, durationSeconds: 2.0)
        try writeWAV(to: wavB, durationSeconds: 2.0)
        let trackA = makeTrack(url: wavA, title: "Stale Song")
        let trackB = makeTrack(url: wavB, title: "Fresh Fallback Song")
        try await db.upsertTracks([trackA, trackB])

        let staleDate = Date(timeIntervalSince1970: 5_000)
        let freshDate = staleDate.addingTimeInterval(60)
        let staleSnapshot = MobileImplicitSessionSnapshot(
            queueTrackIDs: [trackA.id],
            currentQueueIndex: 0,
            elapsedSeconds: 0.2,
            isShuffleEnabled: false,
            repeatMode: .off,
            activeSavedQueueID: nil,
            queueSourceLabel: "Stale File",
            updatedAt: staleDate
        )
        let freshSnapshot = MobileImplicitSessionSnapshot(
            queueTrackIDs: [trackB.id],
            currentQueueIndex: 0,
            elapsedSeconds: 0.9,
            isShuffleEnabled: false,
            repeatMode: .off,
            activeSavedQueueID: nil,
            queueSourceLabel: "Fresh Fallback",
            updatedAt: freshDate
        )

        let encoder = JSONEncoder()
        try encoder.encode(staleSnapshot).write(to: sessionFile, options: .atomic)
        let freshData = try encoder.encode(freshSnapshot)
        appGroupDefaults.set(freshData, forKey: "audio.sonokeep.mobile.implicitSession.v1")

        let picked = MobilePlaybackController.loadImplicitSessionSnapshot(
            fileURL: sessionFile,
            defaultsData: freshData
        )
        XCTAssertEqual(picked, freshSnapshot, "Newer UserDefaults fallback must win over stale file snapshot")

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
        XCTAssertEqual(restored.queue.map(\.id), [trackB.id])
        XCTAssertEqual(restored.queueSourceLabel, "Fresh Fallback")
        XCTAssertEqual(restored.currentTime, 0.9, accuracy: 0.05)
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

    func testRadioManualPlayClearsStaleInterruptionState() {
        let store = MobileRadioStore(userDefaults: makeIsolatedDefaults("radio-stale-interruption"))
        store.isBuiltInSpeakerRoute = { true }
        let station = InternetRadioStation(
            name: "Resumed Radio",
            streamURL: "https://example.invalid/stream.mp3"
        )
        store.player.play(station: station)

        // Interruption begins and headphones unplug, but iOS never delivers .ended.
        store.handleInterruption(type: AVAudioSession.InterruptionType.began.rawValue, options: nil)
        store.handleRouteChange(reasonRaw: AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue)
        XCTAssertNil(store.player.activeStation)

        // Listener explicitly starts the radio again via system Play command.
        XCTAssertTrue(store.answer(.play))
        XCTAssertEqual(store.player.activeStation?.id, station.id)

        // If the listener later pauses and a late/stray .ended(.shouldResume) arrives, radio stays paused.
        XCTAssertTrue(store.answer(.pause))
        store.handleInterruption(
            type: AVAudioSession.InterruptionType.ended.rawValue,
            options: AVAudioSession.InterruptionOptions.shouldResume.rawValue
        )
        XCTAssertNil(store.player.activeStation, "Stale interruption state must be cleared by explicit answer(.play)")

        // And a fresh interruption later on built-in speaker (without unplugging) must still auto-resume,
        // proving stale isInterrupted / outputLeftDuringInterruption flags did not leak across calls.
        XCTAssertTrue(store.answer(.play))
        store.handleInterruption(type: AVAudioSession.InterruptionType.began.rawValue, options: nil)
        store.handleInterruption(
            type: AVAudioSession.InterruptionType.ended.rawValue,
            options: AVAudioSession.InterruptionOptions.shouldResume.rawValue
        )
        XCTAssertEqual(store.player.activeStation?.id, station.id, "Fresh interruption must resume cleanly once stale flags were cleared")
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
            sessionStorageURL: tempDir.appendingPathComponent("cold-bg-session.json"),
            syncInitialBackgroundState: true
        )
        defer { controller.stopPlayback() }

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

        let artHash = "neon-bg-art-\(UUID().uuidString)"
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: 64, height: 64))
        let pngData = renderer.pngData { ctx in
            UIColor(red: 0.2, green: 0.45, blue: 0.85, alpha: 1.0).setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 64, height: 64))
        }
        _ = MobileArtworkCache.shared.storeArtworkData(pngData, hash: artHash)
        defer { MobileArtworkCache.shared.invalidate(hash: artHash) }

        var track = makeTrack(url: wavURL, title: "Background Song", durationSeconds: 1.5)
        track.artworkHash = artHash
        track.lyricsSyncedLRC = "[00:00.50]Quiet night melody"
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

        let bgDeadline = Date().addingTimeInterval(30)
        while (controller.artworkSeed == nil || controller.currentArtworkTintColor == nil || controller.parsedSyncedLyrics.isEmpty)
                && Date() < bgDeadline {
            try? await Task.sleep(for: .milliseconds(25))
        }

        XCTAssertEqual(decodeCounter.withLock { $0 }, 0, "Must not decode spectral waveform while screen is locked in background")
        XCTAssertNil(controller.waveform.loadedTrackID)
        XCTAssertNil(controller.currentArtworkImage, "Must not retain large UI artwork image while in background")
        XCTAssertNotNil(controller.artworkSeed, "Artwork palette must remain ready in background so unlock never flashes default colors")
        XCTAssertNotNil(controller.currentArtworkTintColor, "Artwork tint must remain ready in background")
        XCTAssertEqual(controller.parsedSyncedLyrics.map(\.text), ["Quiet night melody"], "Lyrics must remain ready in background")

        controller.handleEnterForeground()
        XCTAssertEqual(controller.waveform.loadedTrackID, track.id, "Foreground return must hydrate deferred waveform")

        let fgDeadline = Date().addingTimeInterval(30)
        while (controller.currentArtworkImage == nil || controller.artworkSeed == nil || controller.currentArtworkTintColor == nil)
                && Date() < fgDeadline {
            try? await Task.sleep(for: .milliseconds(25))
        }
        XCTAssertNotNil(controller.currentArtworkImage, "Foreground return must rehydrate UI artwork image")
        XCTAssertNotNil(controller.artworkSeed)
        XCTAssertNotNil(controller.currentArtworkTintColor)
        XCTAssertEqual(controller.parsedSyncedLyrics.map(\.text), ["Quiet night melody"])
    }

    // MARK: - Commit 4: Paused Decode Loop Zero-Wakeup, Idle ABX Engine Pause & Loudness BGTask

    func testPausedDecodeLoopEmitsZeroWakeupsAndResumesCleanly() async throws {
        let wavURL = tempDir.appendingPathComponent("paused-wake.wav")
        try writeWAV(to: wavURL, durationSeconds: 6.0)
        let track = makeTrack(url: wavURL, title: "Paused Wake Song", durationSeconds: 6.0)

        let engine = MobileAudioEngine(enableAudioSession: false)
        defer { engine.stop() }
        try await engine.play(track: track, startPaused: true)

        // The buffer is full, and the loop waits, when nothing has woken it for a while. How long the filling takes depends on the machine.
        var wakeupsBefore = engine.decodeLoopWaitWakeupsForTesting &+ 1
        for _ in 0..<50 where wakeupsBefore != engine.decodeLoopWaitWakeupsForTesting {
            wakeupsBefore = engine.decodeLoopWaitWakeupsForTesting
            try? await Task.sleep(for: .milliseconds(200))
        }
        try? await Task.sleep(for: .milliseconds(900))
        let wakeupsAfter = engine.decodeLoopWaitWakeupsForTesting

        XCTAssertEqual(wakeupsAfter, wakeupsBefore, "Paused decode loop must not poll while ring buffer is full")

        // Resuming wakes the decode loop and advances playback cleanly.
        engine.resume()
        XCTAssertEqual(engine.status, .playing)
        let deadline = Date().addingTimeInterval(20)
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

        let completionDeadline = Date().addingTimeInterval(20)
        while !completed && Date() < completionDeadline {
            try? await Task.sleep(for: .milliseconds(25))
        }
        XCTAssertTrue(completed, "Short private audition clip should complete naturally")
        XCTAssertEqual(engine.status, .stopped)

        let pauseDeadline = Date().addingTimeInterval(20)
        while engine.isAudioEngineRunningForTesting && Date() < pauseDeadline {
            try? await Task.sleep(for: .milliseconds(25))
        }
        XCTAssertFalse(engine.isAudioEngineRunningForTesting, "AVAudioEngine must pause after natural private audition completion")
    }

    func testLoudnessBGTaskBatchExpirationCompletesOnceAndGuardsRescheduling() async {
        final class Recorder: @unchecked Sendable {
            private let lock = NSLock()
            var completions: [Bool] = []
            var completedAfterUnwind: [Bool] = []
            var rescheduleCount = 0
            var cancelCount = 0
            private var unwound = false

            func markUnwound() { lock.withLock { unwound = true } }
            func recordComplete(_ ok: Bool) {
                lock.withLock {
                    completions.append(ok)
                    completedAfterUnwind.append(unwound)
                }
            }
            func recordReschedule() { lock.withLock { rescheduleCount += 1 } }
            func recordCancel() { lock.withLock { cancelCount += 1 } }
            func snapshotCompletions() -> [Bool] { lock.withLock { completions } }
        }

        // 1. Expiration waits for `work` to unwind any in-flight SQLite save, then completes once with `false` and reschedules once.
        let expRec = Recorder()
        let (expWork, expire) = MobileLoudnessBackgroundScanner.runBackgroundProcessingBatch(
            maxTracks: 150,
            // Part 2 tests the limit. Here it must not come first: on a busy machine work of the lowest priority can wait over 30 s.
            expirationUnwindLimit: .seconds(600),
            scan: { _ in
                while !Task.isCancelled {
                    try? await Task.sleep(for: .milliseconds(10))
                }
                // Simulate finishing an in-flight SQLite upsert before returning (detached so sleep is not aborted by cancellation).
                await Task.detached { try? await Task.sleep(for: .milliseconds(80)) }.value
                expRec.markUnwound()
                return 3
            },
            cancelScan: { expRec.recordCancel() },
            hasMoreTracks: { true },
            scheduleNext: { expRec.recordReschedule() },
            complete: { expRec.recordComplete($0) }
        )
        expire()
        expire() // Idempotent second call must not double-complete or double-reschedule.
        await expWork.value
        XCTAssertEqual(expRec.completions, [false])
        XCTAssertEqual(expRec.completedAfterUnwind, [true], "complete(false) must wait for scan unwind so SQLite is never mid-save")
        XCTAssertEqual(expRec.rescheduleCount, 1)

        // 2. Bounded unwind limit guarantees `complete(false)` still fires once even if a scan hangs past the limit.
        final class HungGate: @unchecked Sendable {
            private let lock = NSLock()
            private var released = false
            private var continuation: CheckedContinuation<Void, Never>?

            func wait() async {
                await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
                    let shouldResumeNow: Bool = lock.withLock {
                        if released { return true }
                        continuation = cont
                        return false
                    }
                    if shouldResumeNow { cont.resume() }
                }
            }

            func release() {
                let cont: CheckedContinuation<Void, Never>? = lock.withLock {
                    released = true
                    let c = continuation
                    continuation = nil
                    return c
                }
                cont?.resume()
            }
        }
        let hungRec = Recorder()
        let hungGate = HungGate()
        let (hungWork, expireHung) = MobileLoudnessBackgroundScanner.runBackgroundProcessingBatch(
            maxTracks: 150,
            expirationUnwindLimit: .milliseconds(120),
            scan: { _ in
                await hungGate.wait()
                return 0
            },
            cancelScan: { hungRec.recordCancel() },
            hasMoreTracks: { true },
            scheduleNext: { hungRec.recordReschedule() },
            complete: { hungRec.recordComplete($0) }
        )
        expireHung()
        expireHung()
        let hungDeadline = Date().addingTimeInterval(20)
        while hungRec.snapshotCompletions().isEmpty && Date() < hungDeadline {
            try? await Task.sleep(for: .milliseconds(20))
        }
        hungGate.release()
        await hungWork.value
        XCTAssertEqual(hungRec.completions, [false])
        XCTAssertEqual(hungRec.rescheduleCount, 1)

        // 3. Normal batch with scanned == 0 must NOT reschedule (prevents infinite nightly loops on corrupt/evicted files).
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

        // 4. Normal batch with scanned > 0 and remaining tracks reschedules and completes with `true`.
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

    // MARK: - NIO-5: iPad Queue State CoW Avoidance & Zero-Copy Up Next Slices

    func testIPadNowPlayingStateWithoutQueueAvoidsCoWAndPreservesCountAndMark() async throws {
        let db = try LibraryDatabase.inMemory()
        let player = MobilePlaybackController(
            database: db,
            engine: MobileAudioEngine(enableAudioSession: false),
            musicDirectoryURL: tempDir,
            userDefaults: makeIsolatedDefaults("ipad-queue-cow"),
            enableSystemIntegration: false
        )
        defer { player.stopPlayback() }

        let count = 200
        func makeQueue() -> [Track] {
            (0..<count).map { index in
                Track(
                    filePath: tempDir.appendingPathComponent("q-\(index).flac").path,
                    format: .flac,
                    sampleRate: 48_000,
                    bitDepth: 16,
                    channels: 2,
                    durationSeconds: 180,
                    title: "Queue Song \(index)",
                    artists: ["Artist"],
                    album: "Album",
                    albumArtists: ["Artist"]
                )
            }
        }
        await player.play(tracks: makeQueue(), startingAt: 10, sourceLabel: nil, elapsedSeconds: 0, startPaused: true)

        // Capture full mark in a nested scope so the temporary full state releases playback.queue immediately.
        let expectedMark: IPadNowPlayingState.QueueMark? = {
            IPadNowPlayingState(from: player).markOfQueue
        }()
        XCTAssertNotNil(expectedMark)

        let stripped = IPadNowPlayingState(from: player).withoutQueue(revision: player.queueRevision)
        XCTAssertTrue(stripped.queue.isEmpty)
        XCTAssertEqual(stripped.queueCount, count)
        XCTAssertTrue(stripped.canSkipForward)
        XCTAssertNil(stripped.markOfQueue, "Stripped state leaves markOfQueue nil for 1-arg QueueRows safety")
        XCTAssertEqual(stripped.resolvedQueueMark(from: player), expectedMark)

        let cache = IPadDefaultUpNextPanel.QueueRows()
        let plainRows = IPadDefaultUpNextPanel.rows(for: player.queue)
        let resolvedRowsFirst = cache.rows(for: stripped, playback: player)
        let resolvedRowsSecond = cache.rows(for: stripped, playback: player)
        XCTAssertEqual(resolvedRowsFirst.map(\.id), plainRows.map(\.id))
        XCTAssertEqual(resolvedRowsSecond.map(\.id), plainRows.map(\.id))

        // Mutating a single track while holding `stripped` must mutate `player.queue` in place (0 CoW copy).
        var firstMutation = player.queue[5]
        firstMutation.rating = 80
        let ptrBeforeStrippedMutation = player.queue.withUnsafeBufferPointer { $0.baseAddress }
        withExtendedLifetime(stripped) {
            player.syncUpdatedTracks([firstMutation])
        }
        let ptrAfterStrippedMutation = player.queue.withUnsafeBufferPointer { $0.baseAddress }
        XCTAssertEqual(
            ptrBeforeStrippedMutation,
            ptrAfterStrippedMutation,
            "Holding withoutQueue(revision:) state must NOT trigger a CoW copy of playback.queue"
        )
        XCTAssertEqual(player.queue[5].rating, 80)

        let afterStripped = IPadNowPlayingState(from: player).withoutQueue(revision: player.queueRevision)
        XCTAssertNotEqual(stripped, afterStripped, "Revision bump must still trigger state diff")

        // Contrast: holding a full snapshot with materialized `queue` forces a CoW reallocation.
        let heldFull = IPadNowPlayingState(from: player)
        var secondMutation = player.queue[6]
        secondMutation.rating = 100
        let ptrBeforeFullMutation = player.queue.withUnsafeBufferPointer { $0.baseAddress }
        withExtendedLifetime(heldFull) {
            player.syncUpdatedTracks([secondMutation])
        }
        let ptrAfterFullMutation = player.queue.withUnsafeBufferPointer { $0.baseAddress }
        XCTAssertNotEqual(
            ptrBeforeFullMutation,
            ptrAfterFullMutation,
            "Sanity check: holding a full state with queue triggers CoW reallocation"
        )
    }

    func testIPadNowPlayingStateResolvedQueueFallbackAndUpNextSliceDeleteMapping() async throws {
        let db = try LibraryDatabase.inMemory()
        let player = MobilePlaybackController(
            database: db,
            engine: MobileAudioEngine(enableAudioSession: false),
            musicDirectoryURL: tempDir,
            userDefaults: makeIsolatedDefaults("ipad-queue-fallback"),
            enableSystemIntegration: false
        )
        defer { player.stopPlayback() }

        let tracks = (0..<12).map { index in
            Track(
                filePath: tempDir.appendingPathComponent("fb-\(index).flac").path,
                format: .flac,
                sampleRate: 48_000,
                bitDepth: 16,
                channels: 2,
                durationSeconds: 120,
                title: "Fallback Song \(index)",
                artists: ["Artist"],
                album: "Album",
                albumArtists: ["Artist"]
            )
        }
        await player.play(tracks: tracks, startingAt: 4, sourceLabel: nil, elapsedSeconds: 0, startPaused: true)

        let stripped = IPadNowPlayingState(from: player).withoutQueue(revision: player.queueRevision)
        XCTAssertEqual(stripped.resolvedQueue(from: player).map(\.id), tracks.map(\.id))
        XCTAssertTrue(stripped.resolvedQueue(from: nil).isEmpty, "Stripped state falls back to empty state.queue when playback is nil")

        // Standalone/preview states with explicit `queue` (not stripped) keep their own songs regardless of playback.
        let previewTracks = Array(tracks.reversed().prefix(3))
        let previewState = IPadNowPlayingState(queue: previewTracks)
        XCTAssertEqual(previewState.queueCount, 3)
        XCTAssertEqual(previewState.resolvedQueue(from: nil).map(\.id), previewTracks.map(\.id))
        XCTAssertEqual(previewState.resolvedQueue(from: player).map(\.id), previewTracks.map(\.id))

        // Verify zero-copy ArraySlice `.onDelete` index mapping for both Before and Up Next sections.
        let entries = IPadDefaultUpNextPanel.rows(for: tracks)
        let currentIdx = 4
        let previousSlice = entries[0..<currentIdx]
        let upcomingSlice = entries[(currentIdx + 1)..<entries.count]

        XCTAssertEqual(
            IPadDefaultUpNextPanel.mappedQueueIndices(for: IndexSet([0, 2, 99]), in: previousSlice),
            IndexSet([0, 2])
        )
        XCTAssertEqual(
            IPadDefaultUpNextPanel.mappedQueueIndices(for: IndexSet([0, 3, 99]), in: upcomingSlice),
            IndexSet([5, 8])
        )
    }

    func testIPadQueueKeepingUsesResolvedQueueWhenStateStripped() async throws {
        let db = try LibraryDatabase.inMemory()
        let libraryTrack = Track(
            filePath: tempDir.appendingPathComponent("library-song.flac").path,
            format: .flac,
            sampleRate: 48_000,
            bitDepth: 16,
            channels: 2,
            durationSeconds: 180,
            title: "Library Song",
            artists: ["Artist"],
            album: "Album",
            albumArtists: ["Artist"]
        )
        let serverOnlyTrack = Track(
            filePath: tempDir.appendingPathComponent("server-song.flac").path,
            format: .flac,
            sampleRate: 48_000,
            bitDepth: 16,
            channels: 2,
            durationSeconds: 200,
            title: "Server Song",
            artists: ["Artist"],
            album: "Album",
            albumArtists: ["Artist"]
        )
        try await db.upsertTrack(libraryTrack)

        let library = MobileLibraryStore(database: db, inMemory: true)
        await library.reload()
        XCTAssertTrue(library.hasCompletedInitialLoad)

        let player = MobilePlaybackController(
            database: db,
            engine: MobileAudioEngine(enableAudioSession: false),
            musicDirectoryURL: tempDir,
            userDefaults: makeIsolatedDefaults("ipad-queue-keeping"),
            enableSystemIntegration: false
        )
        defer { player.stopPlayback() }

        await player.play(tracks: [libraryTrack, serverOnlyTrack], startingAt: 0, sourceLabel: nil, elapsedSeconds: 0, startPaused: true)

        let stripped = IPadNowPlayingState(from: player).withoutQueue(revision: player.queueRevision)
        XCTAssertTrue(stripped.queue.isEmpty)

        // Using state.resolvedQueue(from: player) sees both tracks and flags the server-only track.
        let keeping = QueueKeeping(queue: stripped.resolvedQueue(from: player), library: library)
        XCTAssertEqual(keeping.keptIDs, [libraryTrack.id])
        XCTAssertTrue(keeping.leavesSongsOut)
        XCTAssertFalse(keeping.isImpossible)
        XCTAssertNotNil(keeping.note)

        // With only server tracks in the queue, QueueKeeping marks saving as impossible.
        await player.play(tracks: [serverOnlyTrack], startingAt: 0, sourceLabel: nil, elapsedSeconds: 0, startPaused: true)
        let serverOnlyStripped = IPadNowPlayingState(from: player).withoutQueue(revision: player.queueRevision)
        let serverOnlyKeeping = QueueKeeping(queue: serverOnlyStripped.resolvedQueue(from: player), library: library)
        XCTAssertTrue(serverOnlyKeeping.keptIDs.isEmpty)
        XCTAssertTrue(serverOnlyKeeping.leavesSongsOut)
        XCTAssertTrue(serverOnlyKeeping.isImpossible)
        XCTAssertEqual(serverOnlyKeeping.note, QueueKeeping.onlyServerSongs)
    }
}

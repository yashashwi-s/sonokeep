import XCTest
import Foundation
import SonoKeepCore
@testable import SonoKeepAudio

/// Regression tests for `MobileAudioEngine` SPSC ring-buffer flush safety,
/// stale `seek(to:)` cancellation & error suppression, refusal/missing/corrupt
/// active-playback teardown, and rapid `play()` / `stop()` race safety.
final class MobileNeonAudioTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("SonoKeepNeonAudio-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let folder {
            try? FileManager.default.removeItem(at: folder)
        }
        try super.tearDownWithError()
    }

    // MARK: - Helpers

    /// Writes a valid stereo 16-bit PCM WAV file with a steady 440 Hz tone.
    private func writeWAV(
        _ name: String,
        sampleRate: Int = 48_000,
        seconds: Double = 40.0
    ) throws -> Track {
        let url = folder.appendingPathComponent("\(name).wav")
        let periodFrames = max(1, sampleRate / 1_000)
        var periodBytes = Data(capacity: periodFrames * 2)
        for index in 0..<periodFrames {
            let sample = Int16((sin(Double(index) / Double(periodFrames) * 2.0 * Double.pi) * 12_000.0).rounded())
            withUnsafeBytes(of: sample.littleEndian) { periodBytes.append(contentsOf: $0) }
        }
        let repeatCount = max(1, Int((seconds * 1_000.0).rounded()))
        let dataBytesCount = periodBytes.count * repeatCount
        var file = Data(capacity: 44 + dataBytesCount)
        func appendASCII(_ value: String) { file.append(contentsOf: value.utf8) }
        func appendLE<T: FixedWidthInteger>(_ value: T) {
            withUnsafeBytes(of: value.littleEndian) { file.append(contentsOf: $0) }
        }
        appendASCII("RIFF")
        appendLE(UInt32(36 + dataBytesCount))
        appendASCII("WAVE")
        appendASCII("fmt ")
        appendLE(UInt32(16))
        appendLE(UInt16(1)) // PCM
        appendLE(UInt16(1)) // mono
        appendLE(UInt32(sampleRate))
        appendLE(UInt32(sampleRate * 2))
        appendLE(UInt16(2))
        appendLE(UInt16(16))
        appendASCII("data")
        appendLE(UInt32(dataBytesCount))
        for _ in 0..<repeatCount {
            file.append(periodBytes)
        }
        try file.write(to: url)
        return Track(
            filePath: url.path,
            format: .wav,
            sampleRate: sampleRate,
            bitDepth: 16,
            channels: 1,
            durationSeconds: seconds,
            isLossless: true,
            title: name,
            artists: ["Test Artist"],
            album: "Neon Audio Album"
        )
    }

    private func makeMissingTrack(_ name: String) -> Track {
        Track(
            filePath: folder.appendingPathComponent("\(name).wav").path,
            format: .wav,
            sampleRate: 48_000,
            bitDepth: 16,
            channels: 2,
            durationSeconds: 40.0,
            isLossless: true,
            title: name,
            artists: ["Test Artist"],
            album: "Neon Audio Album"
        )
    }

    private func writeRefusedWMATrack(_ name: String) throws -> Track {
        let url = folder.appendingPathComponent("\(name).wma")
        try Data("WMA_DUMMY_PAYLOAD".utf8).write(to: url)
        return Track(
            filePath: url.path,
            format: .wma,
            sampleRate: 44_100,
            bitDepth: 16,
            channels: 2,
            durationSeconds: 180.0,
            isLossless: false,
            title: name,
            artists: ["Test Artist"],
            album: "Neon Audio Album"
        )
    }

    private func writeCorruptWAVTrack(_ name: String) throws -> Track {
        let url = folder.appendingPathComponent("\(name).wav")
        try Data("NOT_A_VALID_RIFF_WAVE_HEADER_AT_ALL".utf8).write(to: url)
        return Track(
            filePath: url.path,
            format: .wav,
            sampleRate: 48_000,
            bitDepth: 16,
            channels: 2,
            durationSeconds: 40.0,
            isLossless: true,
            title: name,
            artists: ["Test Artist"],
            album: "Neon Audio Album"
        )
    }

    /// Thread-safe gate hooked into `securityScopedAccessResolver` to pause off-main decode opens deterministically.
    private final class OpenGate: @unchecked Sendable {
        private let lock = NSLock()
        private var held: [String: DispatchSemaphore] = [:]
        private var openedPaths: [String] = []

        func hold(_ track: Track) {
            lock.withLock {
                held[track.filePath] = DispatchSemaphore(value: 0)
            }
        }

        func release(_ track: Track) {
            let sem = lock.withLock { held.removeValue(forKey: track.filePath) }
            sem?.signal()
        }

        func releaseAll() {
            let sems: [DispatchSemaphore] = lock.withLock {
                let values = Array(held.values)
                held.removeAll()
                return values
            }
            for sem in sems {
                sem.signal()
            }
        }

        var opened: [String] {
            lock.withLock { openedPaths }
        }

        func onAccess(_ path: String) {
            guard !Thread.isMainThread else { return }
            let sem: DispatchSemaphore? = lock.withLock {
                openedPaths.append(path)
                return held[path]
            }
            _ = sem?.wait(timeout: .now() + 30)
        }
    }

    @MainActor
    private func eventually(
        timeoutIterations: Int = 500,
        _ condition: () -> Bool
    ) async -> Bool {
        for _ in 0..<timeoutIterations {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return condition()
    }

    // MARK: - 1. SPSC Ring-Buffer & isAudioEngineRunning Flush Contract

    func testRingBufferFlushDefersReadIndexWhenConsumerIsRunningAndResetsWhenStopped() {
        let ring = MobileGaplessRingBuffer(capacityPowerOfTwo: 8_192, fadeFrames: 0)
        let oldL = [Float](repeating: 0.25, count: 1_024)
        let oldR = [Float](repeating: -0.25, count: 1_024)
        let wroteOld = ring.write(left: oldL, right: oldR, frameCount: 1_024)
        XCTAssertEqual(wroteOld, 1_024)
        XCTAssertEqual(ring.currentReadFrame, 0)
        XCTAssertEqual(ring.currentWriteFrame, 1_024)

        // While consumer is running, flush MUST NOT mutate readIndex (SPSC single-writer invariant).
        let originRunning = ring.flush(consumerIsStopped: false)
        XCTAssertEqual(originRunning, 1_024)
        XCTAssertEqual(ring.currentReadFrame, 0, "Producer must never mutate readIndex while consumer is running")
        XCTAssertTrue(ring.isFlushPending)
        XCTAssertEqual(ring.availableToRead, 0)

        // Producer writes post-flush frames; consumer adopts flush target atomically on next read.
        let newL = [Float](repeating: 0.75, count: 256)
        let newR = [Float](repeating: -0.75, count: 256)
        XCTAssertEqual(ring.write(left: newL, right: newR, frameCount: 256), 256)
        XCTAssertEqual(ring.availableToRead, 256)

        var outL = [Float](repeating: 0.0, count: 256)
        var outR = [Float](repeating: 0.0, count: 256)
        let readCount = ring.read(left: &outL, right: &outR, frameCount: 256)
        XCTAssertEqual(readCount, 256)
        XCTAssertFalse(ring.isFlushPending)
        XCTAssertEqual(ring.currentReadFrame, 1_280)
        XCTAssertEqual(outL[0], 0.75, accuracy: 1e-6)
        XCTAssertEqual(outR[255], -0.75, accuracy: 1e-6)

        // When consumer is stopped, flush advances readIndex synchronously and leaves no pending flag.
        XCTAssertEqual(ring.write(left: oldL, right: oldR, frameCount: 1_024), 1_024)
        let originStopped = ring.flush(consumerIsStopped: true)
        XCTAssertEqual(originStopped, 2_304)
        XCTAssertEqual(ring.currentReadFrame, 2_304)
        XCTAssertFalse(ring.isFlushPending)
        XCTAssertEqual(ring.availableToRead, 0)
    }

    @MainActor
    func testSeekFlushHonorsIsAudioEngineRunningInsteadOfPausedFlag() async throws {
        let song = try writeWAV("SeekSPSC", seconds: 40.0)
        let engine = MobileAudioEngine(enableAudioSession: false)
        defer { engine.stop() }

        var lastProgress: Double = -1.0
        engine.onProgressUpdated = { elapsed, _ in
            lastProgress = elapsed
        }

        try await engine.play(track: song, startPaused: true)
        let ctx = try XCTUnwrap(engine.renderContext)
        let primed = await eventually { ctx.ringBuffer.availableToRead > 0 }
        XCTAssertTrue(primed)
        XCTAssertEqual(engine.status, .paused)
        XCTAssertFalse(engine.isAudioEngineRunning.load(ordering: .acquiring))

        let readBeforeRunningSeek = ctx.ringBuffer.currentReadFrame
        let writeBeforeRunningSeek = ctx.ringBuffer.currentWriteFrame
        XCTAssertGreaterThan(writeBeforeRunningSeek, readBeforeRunningSeek)

        // Simulate the pause-fade window where status == .paused / isPlayingFlag == false
        // while AVAudioEngine's render callback is still active.
        engine.isAudioEngineRunning.store(true, ordering: .releasing)
        lastProgress = -1.0
        engine.seek(to: 5.0)
        let firstSeekDone = await eventually { lastProgress >= 4.9 }
        XCTAssertTrue(firstSeekDone)

        // Because isAudioEngineRunning was true, seek MUST defer flush to the consumer
        // rather than mutating readIndex directly from decodeQueue.
        XCTAssertEqual(
            ctx.ringBuffer.currentReadFrame,
            readBeforeRunningSeek,
            "seek(to:) must not reset readIndex directly while isAudioEngineRunning is true"
        )
        XCTAssertTrue(ctx.ringBuffer.isFlushPending)
        XCTAssertGreaterThan(ctx.ringBuffer.availableToRead, 0)

        // Once the consumer is stopped, seek MUST reset readIndex synchronously with no pending flush.
        XCTAssertFalse(engine.isAudioEngineRunning.load(ordering: .acquiring))
        lastProgress = -1.0
        engine.seek(to: 10.0)
        let secondSeekDone = await eventually { lastProgress >= 9.9 }
        XCTAssertTrue(secondSeekDone)
        XCTAssertFalse(ctx.ringBuffer.isFlushPending)
        XCTAssertGreaterThanOrEqual(ctx.ringBuffer.currentReadFrame, writeBeforeRunningSeek)
        XCTAssertGreaterThan(ctx.ringBuffer.availableToRead, 0)
    }

    @MainActor
    func testPlayFlushHonorsIsAudioEngineRunningAndLifecycleStaysSynced() async throws {
        let songA = try writeWAV("PlaySPSC_A", seconds: 40.0)
        let songB = try writeWAV("PlaySPSC_B", seconds: 40.0)
        let engine = MobileAudioEngine(enableAudioSession: false)
        defer { engine.stop() }

        try await engine.play(track: songA, startPaused: true)
        let ctx = try XCTUnwrap(engine.renderContext)
        let primedA = await eventually { ctx.ringBuffer.availableToRead > 0 }
        XCTAssertTrue(primedA)
        XCTAssertEqual(
            engine.isAudioEngineRunning.load(ordering: .acquiring),
            engine.isAudioEngineRunningForTesting
        )

        let readBefore = ctx.ringBuffer.currentReadFrame
        let writeBefore = ctx.ringBuffer.currentWriteFrame
        XCTAssertGreaterThan(writeBefore, readBefore)

        // Set isAudioEngineRunning = true right inside decodeQueue open (after ensureAudioGraphConfigured)
        // to simulate a running consumer during play()'s flush.
        let engineRunningFlag = engine.isAudioEngineRunning
        engine.securityScopedAccessResolver = { _ in
            if !Thread.isMainThread {
                engineRunningFlag.store(true, ordering: .releasing)
            }
            return nil
        }

        try await engine.play(track: songB, startPaused: true)
        XCTAssertEqual(
            ctx.ringBuffer.currentReadFrame,
            readBefore,
            "play(track:) must defer flush via requestFlush() when isAudioEngineRunning is true"
        )
        XCTAssertTrue(ctx.ringBuffer.isFlushPending)

        // Clear the simulated running flag and open songA again while consumer is stopped.
        engine.securityScopedAccessResolver = nil
        engine.isAudioEngineRunning.store(false, ordering: .releasing)
        try await engine.play(track: songA, startPaused: true)
        XCTAssertFalse(ctx.ringBuffer.isFlushPending)
        XCTAssertGreaterThanOrEqual(ctx.ringBuffer.currentReadFrame, writeBefore)

        // Verify isAudioEngineRunning stays in sync across active playback, reset, and stop.
        try await engine.play(track: songA, startPaused: false)
        XCTAssertEqual(
            engine.isAudioEngineRunning.load(ordering: .acquiring),
            engine.isAudioEngineRunningForTesting
        )
        var resetFinished = false
        engine.onMediaServicesReset = { resetFinished = true }
        engine.handleMediaServicesReset()
        XCTAssertFalse(engine.isAudioEngineRunning.load(ordering: .acquiring))
        XCTAssertFalse(engine.isAudioEngineRunningForTesting)
        let didReset = await eventually { resetFinished }
        XCTAssertTrue(didReset)
        XCTAssertEqual(
            engine.isAudioEngineRunning.load(ordering: .acquiring),
            engine.isAudioEngineRunningForTesting
        )

        engine.stop()
        let engineHalted = await eventually {
            !engine.isAudioEngineRunningForTesting
                && !engine.isAudioEngineRunning.load(ordering: .acquiring)
        }
        XCTAssertTrue(engineHalted)
    }

    // MARK: - 2. Stale seek(to:) Cancellation & No Stale onError Emission

    @MainActor
    func testRapidSeeksCancelStaleGenerationsAndLandOnLatestTarget() async throws {
        let song = try writeWAV("RapidSeek", seconds: 40.0)
        let engine = MobileAudioEngine(enableAudioSession: false)
        defer { engine.stop() }

        var progressReports: [Double] = []
        var errors: [String] = []
        engine.onProgressUpdated = { elapsed, _ in
            progressReports.append(elapsed)
        }
        engine.onError = { message in
            errors.append(message)
        }

        try await engine.play(track: song, startPaused: true)
        let primed = await eventually { (engine.renderContext?.ringBuffer.availableToRead ?? 0) > 0 }
        XCTAssertTrue(primed)
        progressReports.removeAll()

        // Burst of back-to-back seeks; earlier generations must be cancelled without regressing final position.
        engine.seek(to: 4.0)
        engine.seek(to: 11.0)
        engine.seek(to: 19.0)
        engine.seek(to: 27.0)

        let reachedTarget = await eventually {
            progressReports.last.map { abs($0 - 27.0) < 0.25 } ?? false
        }
        XCTAssertTrue(reachedTarget)
        try? await Task.sleep(for: .milliseconds(80))

        XCTAssertEqual(engine.currentPlaybackTimeSeconds, 27.0, accuracy: 0.25)
        XCTAssertTrue(errors.isEmpty, "Rapid superseded seeks must not emit errors: \(errors)")
        if let hit27Index = progressReports.firstIndex(where: { abs($0 - 27.0) < 0.25 }) {
            for later in progressReports.suffix(from: hit27Index) {
                XCTAssertGreaterThanOrEqual(later, 26.5, "Stale seek must never overwrite progress after final target")
            }
        }
    }

    @MainActor
    func testStaleSeekCancelledByStopOrReplacementDoesNotEmitStaleError() async throws {
        let songA = try writeWAV("StaleSeekErrorA", seconds: 40.0)
        let songB = try writeWAV("StaleSeekErrorB", seconds: 40.0)
        let engine = MobileAudioEngine(enableAudioSession: false)
        defer { engine.stop() }

        var errors: [String] = []
        var progressAfterSupersede: [Double] = []
        engine.onError = { message in
            errors.append(message)
        }

        // First verify the missing-and-closed stream actually triggers a seek error when NOT superseded.
        try await engine.play(track: songA, startPaused: true)
        let primedA = await eventually { (engine.renderContext?.ringBuffer.availableToRead ?? 0) > 0 }
        XCTAssertTrue(primedA)

        try FileManager.default.removeItem(atPath: songA.filePath)
        engine.decoderStream?.close()
        engine.seek(to: 2.0)
        let gotExpectedError = await eventually { !errors.isEmpty }
        XCTAssertTrue(gotExpectedError, "Sanity check: current-generation seek error should report via onError")

        // Now repeat on a fresh track, but immediately supersede the failing seek with stop().
        errors.removeAll()
        let songC = try writeWAV("StaleSeekErrorC", seconds: 40.0)
        try await engine.play(track: songC, startPaused: true)
        let primedC = await eventually { (engine.renderContext?.ringBuffer.availableToRead ?? 0) > 0 }
        XCTAssertTrue(primedC)

        engine.onProgressUpdated = { elapsed, _ in
            progressAfterSupersede.append(elapsed)
        }
        try FileManager.default.removeItem(atPath: songC.filePath)
        engine.decoderStream?.close()

        engine.seek(to: 3.0)
        engine.stop()

        try? await Task.sleep(for: .milliseconds(150))
        XCTAssertTrue(errors.isEmpty, "Superseded seek after stop() must not emit stale onError: \(errors)")
        XCTAssertTrue(progressAfterSupersede.isEmpty, "Superseded seek after stop() must not emit progress")
        XCTAssertEqual(engine.status, .stopped)

        // Also verify superseding a failing seek with a new play(track:) emits zero stale errors.
        let songD = try writeWAV("StaleSeekErrorD", seconds: 40.0)
        try await engine.play(track: songD, startPaused: true)
        let primedD = await eventually { (engine.renderContext?.ringBuffer.availableToRead ?? 0) > 0 }
        XCTAssertTrue(primedD)
        errors.removeAll()

        try FileManager.default.removeItem(atPath: songD.filePath)
        engine.decoderStream?.close()
        engine.seek(to: 4.0)
        try await engine.play(track: songB, startPaused: true)

        try? await Task.sleep(for: .milliseconds(150))
        XCTAssertTrue(errors.isEmpty, "Superseded seek after play(next) must not emit stale onError: \(errors)")
        XCTAssertEqual(engine.currentTrack?.id, songB.id)
        XCTAssertEqual(engine.status, .paused)
    }

    // MARK: - 3. Refused / Missing / Corrupt Track Stops Active Playback

    @MainActor
    func testRefusedWMATrackStopsActivePlaybackWithNoZombieAudio() async throws {
        let validSong = try writeWAV("ActiveBeforeWMA", seconds: 40.0)
        let wmaTrack = try writeRefusedWMATrack("UnsupportedTrack")
        let engine = MobileAudioEngine(enableAudioSession: false)
        defer { engine.stop() }

        var errors: [String] = []
        engine.onError = { errors.append($0) }

        try await engine.play(track: validSong, startPaused: false)
        let ctx = try XCTUnwrap(engine.renderContext)
        let playing = await eventually {
            engine.status == .playing
                && ctx.isPlayingFlag.load(ordering: .acquiring)
                && ctx.ringBuffer.availableToRead > 0
        }
        XCTAssertTrue(playing)

        do {
            try await engine.play(track: wmaTrack)
            XCTFail("Expected WMA track to be refused")
        } catch {
            // Expected SonoKeepError.unsupportedFormat
        }

        let drained = await eventually { ctx.ringBuffer.availableToRead == 0 }
        XCTAssertTrue(drained, "Ring buffer must be flushed on refusal so no zombie audio remains")
        XCTAssertEqual(engine.status, .stopped)
        XCTAssertNil(engine.currentTrack)
        XCTAssertNil(engine.decoderStream)
        XCTAssertFalse(ctx.isPlayingFlag.load(ordering: .acquiring))
        XCTAssertFalse(engine.isAudioEngineRunning.load(ordering: .acquiring))
        XCTAssertFalse(engine.isAudioEngineRunningForTesting)
        XCTAssertEqual(errors.count, 1)
    }

    @MainActor
    func testMissingTrackStopsActivePlaybackWithNoZombieAudio() async throws {
        let validSong = try writeWAV("ActiveBeforeMissing", seconds: 40.0)
        let missing = makeMissingTrack("DoesNotExist")
        let engine = MobileAudioEngine(enableAudioSession: false)
        defer { engine.stop() }

        var errors: [String] = []
        engine.onError = { errors.append($0) }

        try await engine.play(track: validSong, startPaused: false)
        let ctx = try XCTUnwrap(engine.renderContext)
        let playing = await eventually {
            engine.status == .playing
                && ctx.isPlayingFlag.load(ordering: .acquiring)
                && ctx.ringBuffer.availableToRead > 0
        }
        XCTAssertTrue(playing)

        do {
            try await engine.play(track: missing)
            XCTFail("Expected missing track to throw fileNotFound")
        } catch {
            // Expected SonoKeepError.fileNotFound
        }

        let drained = await eventually { ctx.ringBuffer.availableToRead == 0 }
        XCTAssertTrue(drained, "Ring buffer must be flushed on missing track so no zombie audio remains")
        XCTAssertEqual(engine.status, .stopped)
        XCTAssertNil(engine.currentTrack)
        XCTAssertNil(engine.decoderStream)
        XCTAssertFalse(ctx.isPlayingFlag.load(ordering: .acquiring))
        XCTAssertFalse(engine.isAudioEngineRunning.load(ordering: .acquiring))
        XCTAssertFalse(engine.isAudioEngineRunningForTesting)
        XCTAssertEqual(errors.count, 1)
    }

    @MainActor
    func testCorruptTrackThrowingDuringDecodeOpenStopsActivePlayback() async throws {
        let validSong = try writeWAV("ActiveBeforeCorrupt", seconds: 40.0)
        let corruptTrack = try writeCorruptWAVTrack("CorruptHeader")
        let engine = MobileAudioEngine(enableAudioSession: false)
        defer { engine.stop() }

        var errors: [String] = []
        engine.onError = { errors.append($0) }

        try await engine.play(track: validSong, startPaused: false)
        let ctx = try XCTUnwrap(engine.renderContext)
        let playing = await eventually {
            engine.status == .playing
                && ctx.isPlayingFlag.load(ordering: .acquiring)
                && ctx.ringBuffer.availableToRead > 0
        }
        XCTAssertTrue(playing)

        do {
            try await engine.play(track: corruptTrack)
            XCTFail("Expected corrupt WAV to fail opening on decodeQueue")
        } catch {
            // Expected decoder open failure caught by play()'s catch block
        }

        let drained = await eventually { ctx.ringBuffer.availableToRead == 0 }
        XCTAssertTrue(drained, "Ring buffer must be flushed when play() catches a decoder error")
        XCTAssertEqual(engine.status, .stopped)
        XCTAssertNil(engine.currentTrack)
        XCTAssertNil(engine.decoderStream)
        XCTAssertFalse(ctx.isPlayingFlag.load(ordering: .acquiring))
        XCTAssertFalse(engine.isAudioEngineRunning.load(ordering: .acquiring))
        XCTAssertFalse(engine.isAudioEngineRunningForTesting)
        XCTAssertEqual(errors.count, 1)
    }

    // MARK: - 4. Rapid play() / stop() Race Safety

    @MainActor
    func testStopDuringInFlightPlayPreventsStaleFlushAndPrimingWrites() async throws {
        let songA = try writeWAV("RaceStopA", seconds: 40.0)
        let songB = try writeWAV("RaceStopB", seconds: 40.0)
        let gate = OpenGate()
        let engine = MobileAudioEngine(enableAudioSession: false)
        engine.securityScopedAccessResolver = { path in
            gate.onAccess(path)
            return nil
        }
        defer {
            gate.releaseAll()
            engine.stop()
        }

        try await engine.play(track: songA, startPaused: true)
        let ctx = try XCTUnwrap(engine.renderContext)
        let primedA = await eventually { ctx.ringBuffer.availableToRead > 0 }
        XCTAssertTrue(primedA)

        // Hold songB mid-open on decodeQueue, then cancel it with stop() before flush/priming runs.
        gate.hold(songB)
        let openingTask = Task { @MainActor in
            try await engine.play(track: songB, startPaused: false)
        }
        let enteredOpen = await eventually { gate.opened.contains(songB.filePath) }
        XCTAssertTrue(enteredOpen)

        engine.stop()
        gate.release(songB)
        try await openingTask.value

        try? await Task.sleep(for: .milliseconds(80))
        XCTAssertEqual(engine.status, .stopped)
        XCTAssertNil(engine.currentTrack)
        XCTAssertNil(engine.decoderStream)
        XCTAssertFalse(ctx.isPlayingFlag.load(ordering: .acquiring))
        XCTAssertFalse(engine.isAudioEngineRunning.load(ordering: .acquiring))
        XCTAssertEqual(
            ctx.ringBuffer.availableToRead,
            0,
            "Cancelled play() must not prime frames into ring buffer after stop()"
        )
    }

    @MainActor
    func testRapidInterleavedPlayAndStopStressConvergesCleanly() async throws {
        let tracks = try [
            writeWAV("Stress1", seconds: 20.0),
            writeWAV("Stress2", seconds: 20.0),
            writeWAV("Stress3", seconds: 20.0)
        ]
        let engine = MobileAudioEngine(enableAudioSession: false)
        defer { engine.stop() }

        var errors: [String] = []
        engine.onError = { errors.append($0) }

        @MainActor
        final class StartCounter {
            var count: Int = 0
        }

        let stopPhaseStarted = StartCounter()
        var tasks: [Task<Void, Never>] = []
        for idx in 0..<12 {
            let track = tracks[idx % tracks.count]
            let startPaused = idx.isMultiple(of: 2)
            tasks.append(Task { @MainActor in
                stopPhaseStarted.count += 1
                try? await engine.play(track: track, startPaused: startPaused)
            })
            if idx % 3 == 2 {
                engine.stop()
            }
            try? await Task.sleep(for: .milliseconds(3))
        }

        // Wait until every spawned task has entered play() on MainActor, then supersede all with stop().
        let allStopPhaseStarted = await eventually { stopPhaseStarted.count == 12 }
        XCTAssertTrue(allStopPhaseStarted)
        engine.stop()
        for task in tasks {
            await task.value
        }
        let engineHalted = await eventually {
            !engine.isAudioEngineRunningForTesting
                && !engine.isAudioEngineRunning.load(ordering: .acquiring)
        }
        XCTAssertTrue(engineHalted)

        XCTAssertEqual(engine.status, .stopped)
        XCTAssertNil(engine.currentTrack)
        XCTAssertNil(engine.decoderStream)
        XCTAssertFalse(engine.renderContext?.isPlayingFlag.load(ordering: .acquiring) ?? false)
        XCTAssertTrue(errors.isEmpty, "Valid rapid play/stop transitions must not emit errors: \(errors)")

        // Now burst rapid skips ending with a definitive final play(track:).
        let finalTrack = tracks[2]
        let skipPhaseStarted = StartCounter()
        var skipTasks: [Task<Void, Never>] = []
        for idx in 0..<6 {
            let track = tracks[idx % 2]
            skipTasks.append(Task { @MainActor in
                skipPhaseStarted.count += 1
                try? await engine.play(track: track, startPaused: true)
            })
        }
        let allSkipsStarted = await eventually { skipPhaseStarted.count == 6 }
        XCTAssertTrue(allSkipsStarted)
        try await engine.play(track: finalTrack, startPaused: true)
        for task in skipTasks {
            await task.value
        }

        XCTAssertEqual(engine.status, .paused)
        XCTAssertEqual(engine.currentTrack?.id, finalTrack.id)
        XCTAssertEqual(engine.decoderStream?.currentTrack.id, finalTrack.id)
        XCTAssertEqual(
            engine.isAudioEngineRunning.load(ordering: .acquiring),
            engine.isAudioEngineRunningForTesting
        )
        XCTAssertTrue(errors.isEmpty)
    }
}

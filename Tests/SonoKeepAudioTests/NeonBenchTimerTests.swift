import Foundation
import XCTest
import SonoKeepTestSupport
@testable import SonoKeepAudio
@testable import SonoKeepCore

final class NeonBenchTimerTests: XCTestCase {

    private func pushSineAudio(
        into slabs: ProbeSlabs,
        chunks: Int,
        sampleRate: Double = 48_000.0,
        generation: UInt64 = 1,
        captureDry: Bool = true
    ) {
        let count = ProbeSlabs.frames
        var left = [Float](repeating: 0, count: count)
        var right = [Float](repeating: 0, count: count)
        var sampleIndex = 0
        let step = 2.0 * Double.pi * 440.0 / sampleRate
        for _ in 0..<chunks {
            for i in 0..<count {
                let s = 0.5 * Float(sin(step * Double(sampleIndex + i)))
                left[i] = s
                right[i] = s
            }
            let mediaStart = Double(sampleIndex) / sampleRate
            slabs.beginChunk()
            left.withUnsafeBufferPointer { lBuf in
                right.withUnsafeBufferPointer { rBuf in
                    if captureDry {
                        slabs.captureDry(lBuf.baseAddress!, rBuf.baseAddress!, count: count)
                    }
                    slabs.push(
                        lBuf.baseAddress!,
                        rBuf.baseAddress!,
                        count: count,
                        sampleRate: sampleRate,
                        generation: generation,
                        mediaStart: mediaStart,
                        rate: 1.0,
                        reliable: true
                    )
                }
            }
            sampleIndex += count
        }
    }

    @MainActor
    func testBenchTimerStopsWhenNonLiveAndResumesWhenLive() async throws {
        let slabs = ProbeSlabs()
        let replay = PrivatePCMSource()
        let bench = BenchProbeEngine(slabs: slabs, replay: replay)

        let token = bench.observeBench(BenchSettings()) { _ in }
        defer { bench.removeBenchObserver(token) }

        XCTAssertTrue(bench.isPollingTimerActiveForTesting, "Default observeBench must start live polling timer")
        XCTAssertTrue(slabs.enabled, "Live observer must enable ProbeSlabs gate")

        let wakesBeforeLive = bench.pollingWakeCountForTesting
        await eventually { bench.pollingWakeCountForTesting > wakesBeforeLive }
        let wakesAfterLive = bench.pollingWakeCountForTesting
        XCTAssertGreaterThan(wakesAfterLive, wakesBeforeLive, "Live bench observer must tick while active")

        // Pause / hide / blind-test -> non-live suspends timer completely without removing observer
        bench.setBenchObserverLive(token, live: false)
        XCTAssertFalse(bench.isPollingTimerActiveForTesting, "Non-live observer must suspend the 166 Hz timer")
        XCTAssertFalse(slabs.enabled, "Non-live observer must disable ProbeSlabs gate")

        // A tick that was already on its way may still arrive.
        try await Task.sleep(for: .milliseconds(30))
        let wakesPausedStart = bench.pollingWakeCountForTesting
        try await Task.sleep(for: .milliseconds(120))
        let wakesPausedEnd = bench.pollingWakeCountForTesting
        XCTAssertEqual(wakesPausedEnd, wakesPausedStart, "Paused/hidden bench timer must produce 0 wakeups")

        // Resume live polling
        bench.setBenchObserverLive(token, live: true)
        XCTAssertTrue(bench.isPollingTimerActiveForTesting, "Returning to live must resume polling timer")
        XCTAssertTrue(slabs.enabled, "Returning to live must re-enable ProbeSlabs gate")

        let wakesResumedStart = bench.pollingWakeCountForTesting
        await eventually { bench.pollingWakeCountForTesting > wakesResumedStart }
        let wakesResumedEnd = bench.pollingWakeCountForTesting
        XCTAssertGreaterThan(wakesResumedEnd, wakesResumedStart, "Resumed live observer must tick again")
    }

    @MainActor
    func testBenchTimerStartsSuspendedWhenObservedNonLive() async throws {
        let slabs = ProbeSlabs()
        let replay = PrivatePCMSource()
        let bench = BenchProbeEngine(slabs: slabs, replay: replay)

        let token = bench.observeBench(BenchSettings(), live: false) { _ in }
        defer { bench.removeBenchObserver(token) }

        XCTAssertFalse(bench.isPollingTimerActiveForTesting, "Non-live subscription must not start the 166 Hz timer")
        XCTAssertFalse(slabs.enabled, "Non-live subscription must keep ProbeSlabs gate disabled")

        let wakesStart = bench.pollingWakeCountForTesting
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(bench.pollingWakeCountForTesting, wakesStart, "Non-live subscription must produce 0 wakeups")

        bench.setBenchObserverLive(token, live: true)
        XCTAssertTrue(bench.isPollingTimerActiveForTesting)
        await eventually { bench.pollingWakeCountForTesting > wakesStart }
        XCTAssertGreaterThan(bench.pollingWakeCountForTesting, wakesStart)
    }

    @MainActor
    func testBenchPauseThenHoldPreservesHistoryEpochScrubAndCrossfeedListen() async throws {
        let slabs = ProbeSlabs()
        let replay = PrivatePCMSource()
        let bench = BenchProbeEngine(slabs: slabs, replay: replay)
        bench.outputRate = { 48_000.0 }
        bench.ensurePrivateOutputRunning = { _ in }

        let trackID = UUID()
        bench.reset(track: trackID, generation: 1)

        var receivedFrames: [BenchFrame] = []
        let token = bench.observeBench(BenchSettings()) { frame in
            receivedFrames.append(frame)
        }
        defer { bench.removeBenchObserver(token) }

        bench.armDifference(true)
        XCTAssertTrue(bench.isPollingTimerActiveForTesting)

        // Push ~0.64s (60 * 512 = 30,720 frames) so both Hold and Crossfeed Listen have full dry pre-roll
        pushSineAudio(into: slabs, chunks: 60, sampleRate: 48_000.0, generation: 1, captureDry: true)
        await bench.drainNowForTesting()
        await eventually { !receivedFrames.isEmpty }

        guard let liveFrame = receivedFrames.last else {
            XCTFail("Expected at least one live BenchFrame before pausing")
            return
        }

        // Pause playback -> timer suspends, but history/channels/epoch remain intact
        bench.setBenchObserverLive(token, live: false)
        XCTAssertFalse(bench.isPollingTimerActiveForTesting)
        try await Task.sleep(for: .milliseconds(30))
        let pausedWakes = bench.pollingWakeCountForTesting
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(bench.pollingWakeCountForTesting, pausedWakes, "Paused bench must have 0 timer wakeups")

        // Pause-then-Hold must still succeed using preserved history & epoch
        let slice1 = try await bench.holdBench(at: 15_360)
        XCTAssertEqual(slice1.epoch, liveFrame.epoch, "Epoch must stay identical across pause -> hold")
        XCTAssertEqual(slice1.trackID, trackID)
        XCTAssertTrue(slice1.canTransferToRehearsal, "Held slice after pause must preserve Rehearse passage provenance")
        XCTAssertFalse(bench.isPollingTimerActiveForTesting, "Timer must stay stopped after hold")

        // Scrubbing while held and paused must continue to work with zero timer wakes
        let slice2 = try await bench.holdBench(at: 18_000)
        XCTAssertEqual(slice2.epoch, liveFrame.epoch)
        XCTAssertFalse(bench.isPollingTimerActiveForTesting)

        // Crossfeed Listen on held slice must succeed with preserved dry history
        try await bench.listen(slice1, preset: .default, output: .difference)
        XCTAssertTrue(replay.isActive, "Crossfeed Listen must replay preserved dry excerpt while held/paused")
        bench.stopListening()

        let heldWakesEnd = bench.pollingWakeCountForTesting
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(bench.pollingWakeCountForTesting, heldWakesEnd, "Held + scrubbed bench must produce 0 wakeups")
    }

    @MainActor
    func testBenchHoldStopsTimerImmediatelyAndSecondLiveObserverStillPolls() async throws {
        let slabs = ProbeSlabs()
        let replay = PrivatePCMSource()
        let bench = BenchProbeEngine(slabs: slabs, replay: replay)
        bench.reset(track: UUID(), generation: 1)

        let tokenA = bench.observeBench(BenchSettings()) { _ in }
        defer { bench.removeBenchObserver(tokenA) }

        pushSineAudio(into: slabs, chunks: 50, sampleRate: 48_000.0, generation: 1, captureDry: false)
        await bench.drainNowForTesting()

        // Holding channel A directly must suspend timer even without setBenchObserverLive(false)
        _ = try await bench.holdBench(at: 12_000)
        XCTAssertFalse(bench.isPollingTimerActiveForTesting, "Holding the only observer must stop the 166 Hz timer")
        XCTAssertFalse(slabs.enabled, "Holding the only observer must disable ProbeSlabs gate")

        try await Task.sleep(for: .milliseconds(30))
        let heldWakes = bench.pollingWakeCountForTesting
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(bench.pollingWakeCountForTesting, heldWakes, "Held channel must produce 0 wakeups")

        // Adding a second unheld live observer must resume polling for that observer
        let tokenB = bench.observeBench(BenchSettings()) { _ in }
        defer { bench.removeBenchObserver(tokenB) }

        XCTAssertTrue(bench.isPollingTimerActiveForTesting, "Second live unheld observer must resume polling")
        XCTAssertTrue(slabs.enabled)
        await eventually { bench.pollingWakeCountForTesting > heldWakes }
        XCTAssertGreaterThan(bench.pollingWakeCountForTesting, heldWakes)

        // Pausing second observer stops timer again while channel A remains held
        bench.setBenchObserverLive(tokenB, live: false)
        XCTAssertFalse(bench.isPollingTimerActiveForTesting)
        try await Task.sleep(for: .milliseconds(30))
        let afterPauseWakes = bench.pollingWakeCountForTesting
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(bench.pollingWakeCountForTesting, afterPauseWakes)
    }
}

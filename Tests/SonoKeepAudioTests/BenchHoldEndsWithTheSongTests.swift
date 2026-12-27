import Foundation
import SonoKeepTestSupport
import XCTest
@testable import SonoKeepAudio
@testable import SonoKeepCore

/// Target: SonoKeepAudioTests. For number 81, on `claude/neon-speed-wip-battery`.
/// Hold on the Bench page keeps a moment of the song. With the next song or after a jump that moment is gone, so the page
/// has to get live pictures again, as it did before d7138c90.
@MainActor
final class BenchHoldEndsWithTheSongTests: XCTestCase {
    @MainActor private final class Received {
        var frames: [BenchFrame] = []
    }

    private func pushTone(into slabs: ProbeSlabs, generation: UInt64) {
        let count = ProbeSlabs.frames, rate = 48_000.0
        let step: Double = 2.0 * Double.pi * 440.0 / rate
        for chunk in 0..<60 {
            let first = chunk * count
            let tone: [Float] = (0..<count).map { 0.5 * Float(sin(step * Double(first + $0))) }
            tone.withUnsafeBufferPointer { samples in
                guard let base = samples.baseAddress else { return }
                slabs.beginChunk()
                slabs.push(
                    base, base, count: count, sampleRate: rate, generation: generation,
                    mediaStart: Double(first) / rate, rate: 1.0, reliable: true
                )
            }
        }
    }

    /// `stopsWhileHeld`: the page on the Mac stops the pictures while something is held, the one on the iPhone does not.
    private func check(stopsWhileHeld: Bool, jumpsInTheSameSong: Bool) async throws {
        let slabs = ProbeSlabs()
        let bench = BenchProbeEngine(slabs: slabs, replay: PrivatePCMSource())
        let song = UUID(), next = jumpsInTheSameSong ? song : UUID()
        bench.reset(track: song, generation: 1)
        let received = Received()
        let token = bench.observeBench(BenchSettings()) { received.frames.append($0) }
        defer { bench.removeBenchObserver(token) }

        await bench.drainNowForTesting()
        pushTone(into: slabs, generation: 1)
        await bench.drainNowForTesting()
        let held = try await bench.holdBench(at: 12_000)
        XCTAssertEqual(held.trackID, song)
        if stopsWhileHeld { bench.setBenchObserverLive(token, live: false) }

        bench.reset(track: next, generation: 2)
        await bench.drainNowForTesting()
        pushTone(into: slabs, generation: 2)
        await bench.drainNowForTesting()
        let isLive = await eventually(within: 2) {
            received.frames.contains { $0.epoch > held.epoch && $0.slice?.trackID == next }
        }
        XCTAssertTrue(isLive, "The page stays on the old moment")
    }

    /// Red now.
    func testTheNextSongEndsHoldOnTheMac() async throws {
        try await check(stopsWhileHeld: true, jumpsInTheSameSong: false)
    }

    /// Red now.
    func testTheNextSongEndsHoldOnTheIPhone() async throws {
        try await check(stopsWhileHeld: false, jumpsInTheSameSong: false)
    }

    /// Red now.
    func testAJumpEndsHold() async throws {
        try await check(stopsWhileHeld: true, jumpsInTheSameSong: true)
        try await check(stopsWhileHeld: false, jumpsInTheSameSong: true)
    }

    /// A guard, green before and after the repair: a page that is hidden or paused, without Hold, stays asleep.
    func testAPageThatIsHiddenStaysAsleepWithTheNextSong() async throws {
        let slabs = ProbeSlabs()
        let bench = BenchProbeEngine(slabs: slabs, replay: PrivatePCMSource())
        let token = bench.observeBench(BenchSettings(), live: false) { _ in }
        defer { bench.removeBenchObserver(token) }
        bench.reset(track: UUID(), generation: 2)
        await bench.drainNowForTesting()
        XCTAssertFalse(bench.isPollingTimerActiveForTesting)
        XCTAssertFalse(slabs.enabled)
    }
}

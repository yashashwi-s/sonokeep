import Darwin
import Foundation
import XCTest
@testable import SonoKeepAudio
@testable import SonoKeepCore

/// What hours of listening bring: hundreds of songs, headphones pulled out, files that stop in the middle.
@MainActor
final class PlayerEnduranceTests: XCTestCase {
    private var folder: URL!

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("SonoKeepEndurance-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: folder)
    }

    private func songs(_ lengths: [Int]) throws -> [CountedSong] {
        try lengths.enumerated().map { try CountedSong(number: $0.offset + 1, frames: $0.element, album: "Album \($0.offset / 2)", in: folder) }
    }

    private func inUse() -> (files: Int, threads: Int, megabytes: Double) {
        let files = (0..<Int32(getdtablesize())).filter { fcntl($0, F_GETFD) != -1 }.count
        var list: thread_act_array_t?
        var threads: mach_msg_type_number_t = 0
        if task_threads(mach_task_self_, &list, &threads) == KERN_SUCCESS, let list {
            for index in 0..<Int(threads) { mach_port_deallocate(mach_task_self_, list[index]) }
            vm_deallocate(mach_task_self_, vm_address_t(UInt(bitPattern: list)), vm_size_t(Int(threads) * MemoryLayout<thread_t>.size))
        }
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        _ = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
        }
        return (files, Int(threads), Double(info.phys_footprint) / 1_048_576)
    }

    /// `SONOKEEP_ENDURANCE_SONGS` plays more songs.
    func testManySongsLeaveNothingBehind() async throws {
        let count = ProcessInfo.processInfo.environment["SONOKEEP_ENDURANCE_SONGS"].flatMap(Int.init) ?? 60
        let songs = try songs([20_000, 16_000, 24_000, 12_000])
        func listen(to count: Int) async {
            let player = OfflinePlayer(songs: songs, speed: 40)
            player.queue.repeatMode = .all
            await player.play(songs)
            for number in 0..<count {
                switch number % 4 {
                case 0: await player.next()
                case 1: try? await player.engine.seek(to: 0.2)
                case 2: player.engine.togglePlayPause(); player.engine.togglePlayPause()
                default: break
                }
                await player.listen(9_000)
            }
            XCTAssertEqual(player.problems, [])
            player.close()
        }
        await listen(to: 20)
        try await Task.sleep(for: .milliseconds(300))
        let before = inUse()
        for _ in 0..<4 { await listen(to: count / 4) }
        try await Task.sleep(for: .milliseconds(300))
        let after = inUse()
        XCTAssertLessThanOrEqual(after.files, before.files + 2, "open files")
        XCTAssertLessThanOrEqual(after.threads, before.threads + 12, "threads")
        XCTAssertLessThan(after.megabytes, before.megabytes + 40, "memory")
    }

    /// Two to three seconds are buffered, and a new speed was only heard behind them.
    func testANewSpeedIsHeardAtOnce() async throws {
        let player = OfflinePlayer(songs: try songs([120_000, 120_000]), speed: 1)
        await player.play(player.songs)
        await player.listen(6_000)
        player.engine.playbackSpeedRate = 2
        let changed = player.left.count
        let deadline = ContinuousClock.now + .seconds(45)
        while player.engine.renderState.currentPositionSnapshot().mediaSpeedRate < 1.9, player.left.count < changed + 80_000 {
            guard .now < deadline else {
                XCTFail("the new speed was not heard: \(player.engine.status), \(player.engine.renderState.ringBuffer.availableToRead) frames buffered")
                break
            }
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertLessThan(player.left.count - changed, 22_050, "frames until the new speed was heard")
        await player.listen(8_000)
        XCTAssertLessThan(player.biggestStep().step, 0.05)
        XCTAssertEqual(player.problems, [])
        player.close()
    }

    /// The repeats that are already buffered do not play on after the loop is cleared.
    func testAClearedLoopStopsRepeatingAtOnce() async throws {
        let player = OfflinePlayer(songs: try songs([120_000]), speed: 1)
        await player.play(player.songs)
        // On whole waves of the tone (171 in this song), so that a repeat is no jump. Whether one is heard depends on how much
        // the reader has buffered before the loop is set.
        let wave = 120_000.0 / 171 / 44_100
        player.engine.setLoopPointA(6 * wave)
        player.engine.setLoopPointB(19 * wave)
        await player.listen(30_000)
        player.engine.clearABLoop()
        let cleared = player.left.count
        await player.listen(40_000)
        // Nearly a second later the song is far behind the end of the loop, in one piece.
        XCTAssertGreaterThan(player.engine.liveCurrentTimeSeconds, 0.6)
        let repeats = player.runs().dropFirst().filter { $0.at > cleared + 11_025 && $0.frame < 6_000 }
        XCTAssertTrue(repeats.isEmpty, "\(repeats.count) repeats after the loop was cleared at \(cleared)")
        XCTAssertEqual(player.problems, [])
        XCTAssertLessThan(player.biggestStep().step, 0.05)
        player.close()
    }

    /// The speed effect holds back up to 80 ms of music. The next song was shown, and got its own loudness, that much early.
    func testAtHalfSpeedTheNextSongIsShownWhenItIsHeard() async throws {
        let player = OfflinePlayer(songs: try songs([30_000, 60_000]), speed: 4)
        player.engine.playbackSpeedRate = 0.5
        await player.play(player.songs)
        await player.listen(80_000)
        // The right side carries the number of the song: up to 0.021 for the first, from 0.031 for the second.
        let heard = try XCTUnwrap(player.right.firstIndex { $0 > 0.026 })
        let shown = try XCTUnwrap(player.finished.first { $0.song == 1 }).at
        // The effect may choose music from 768 frames further on (1,536 at half speed), fades it in over 1,536 frames, and the
        // player reports once a block of 512. Together at most 2,816; before the repair it was more than 4,000 too early.
        XCTAssertEqual(Double(shown), Double(heard), accuracy: 2_816)
        XCTAssertEqual(player.problems, [])
        player.close()
    }

    /// At 96 kHz the buffer has less room left than the speed effect holds back, so samples were lost at a change.
    func testChangingTheSpeedWhilePlayingNeverClicks() async throws {
        let songs = try (1...2).map { try CountedSong(number: $0, frames: 120_000, album: "Album", sampleRate: 96_000, in: folder) }
        for keepsPitch in [true, false] {
            let player = OfflinePlayer(songs: songs, speed: 40)
            player.queue.repeatMode = .all
            player.engine.preservePitchOnSpeedChange = keepsPitch
            await player.play(songs)
            for speed in [1.5, 1.0, 0.75, 0.8, 1.0, 1.25, 1.6, 1.0] {
                player.engine.playbackSpeedRate = speed
                await player.listen(12_000)
            }
            await player.listen(300_000)
            XCTAssertEqual(player.problems, [])
            // The tones move by 0.0022 a sample, at the highest speed by 0.0035.
            let step = player.biggestStep()
            XCTAssertLessThan(step.step, 0.01, "pitch kept: \(keepsPitch), at \(step.at) of \(player.left.count)")
            player.close()
        }
    }

    /// The song and the place in it stay, whatever is pressed while there is nothing to play on.
    func testUnpluggingTheOutputKeepsSongAndPlace() async throws {
        let songs = try songs([90_000, 80_000, 100_000])
        for round in 0..<6 {
            var random = SeededRandom(UInt64(500 + round))
            let player = OfflinePlayer(songs: songs)
            defer { player.close() }
            player.queue.repeatMode = .all
            player.engine.pauseOnOutputDeviceDisconnect = true
            player.command("play")
            await player.play(songs)
            for _ in 0..<5 {
                await player.listen(3_000 + random.below(30_000))
                await player.settle()
                guard let heard = player.left.isEmpty ? nil : player.place(of: player.left.count - 1) else { continue }
                player.command("unplugged")
                player.engine.handleActiveDeviceLost()
                // A Mac without any other output stops; the app then starts the song again.
                guard player.engine.status == .paused else { break }
                XCTAssertEqual(player.shownSong, "song \(heard.song)", "round \(round)")
                let place = player.engine.currentTimeSeconds * 44_100
                XCTAssertEqual(place, Double(heard.frame), accuracy: 600, "round \(round)")
                switch random.below(4) {
                case 0:
                    player.command("next")
                    await player.next()
                case 1:
                    player.command("seek")
                    try await player.engine.seek(to: 0.5)
                    XCTAssertEqual(player.engine.currentTimeSeconds, 0.5, accuracy: 0.001, "round \(round)")
                    player.engine.resume()
                default:
                    player.command("resume")
                    player.engine.resume()
                }
                // The output is opened again in the background.
                for _ in 0..<500 where player.engine.status != .playing { try await Task.sleep(for: .milliseconds(10)) }
                await player.checkWhatIsShown()
                XCTAssertEqual(player.engine.status, .playing, "round \(round)")
            }
            XCTAssertEqual(player.problems, [], "round \(round)")
        }
    }

    /// A download that broke off: the header promises more than there is.
    func testASongThatBreaksOffEndsOnceAndTheNextFollows() async throws {
        let songs = try songs([40_000, 60_000, 30_000])
        let file = try Data(contentsOf: URL(fileURLWithPath: songs[1].track.filePath))
        for kept in [44 + 8 * 25_000, 44 + 8 * 25_000 + 3] {
            try file.prefix(kept).write(to: URL(fileURLWithPath: songs[1].track.filePath))
            let player = OfflinePlayer(songs: songs)
            defer { player.close() }
            await player.play(songs)
            await player.listen(140_000)
            XCTAssertEqual(player.problems, [])
            XCTAssertEqual(player.engine.status, .stopped)
            XCTAssertEqual(player.finished.map(\.song), [1, 2, 3])
            let runs = player.runs()
            XCTAssertEqual(runs.map(\.song), [1, 2, 3])
            XCTAssertEqual(runs.map(\.count).last, 30_000)
            XCTAssertEqual(runs.count > 1 ? runs[1].count : 0, 25_000)
        }
    }
}

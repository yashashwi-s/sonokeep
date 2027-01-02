import AVFoundation
import XCTest
@testable import SonoKeep
@testable import SonoKeepAudio
@testable import SonoKeepCore

/// Presses the buttons of the iPhone and iPad player in random, repeatable order and listens to every sample that comes out.
/// The Mac has the same in `PlayerStateMachineTests`.
///
/// `SONOKEEP_PLAYER_ROUNDS` runs more rounds, `SONOKEEP_PLAYER_START` starts from another round.
@MainActor
final class MobileStateMachineTests: XCTestCase {
    private var folder: URL!
    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("SonoKeepPhonePlayer-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: folder)
    }

    private func rounds(_ usual: Int) -> Range<Int> {
        let environment = ProcessInfo.processInfo.environment
        let start = environment["SONOKEEP_PLAYER_START"].flatMap(Int.init) ?? 0
        return start..<(start + (environment["SONOKEEP_PLAYER_ROUNDS"].flatMap(Int.init) ?? usual))
    }

    private func songs(_ lengths: [Int], albums: Int = 1) throws -> [MarkedSong] {
        try lengths.enumerated().map {
            try MarkedSong(number: $0.offset + 1, frames: $0.element, album: "Album \($0.offset / max(1, albums))", in: folder)
        }
    }

    private func report(_ player: OfflinePhone, _ label: String, file: StaticString = #filePath, line: UInt = #line) {
        for problem in player.problems.prefix(5) { XCTFail("\(label): \(problem)", file: file, line: line) }
    }

    /// The simple case first: an album from start to end is its files, one after the other.
    func testAnAlbumIsHeardSampleBySample() async throws {
        let songs = try songs([60_000, 48_000, 100_001, 30_011, 70_000], albums: 9)
        let player = try await OfflinePhone(songs: songs, in: folder)
        defer { player.close() }
        player.waitsForTheNextSong = true
        await player.listen(400_000)
        XCTAssertEqual(player.controller.playbackStatus, .stopped)
        let runs = player.runs()
        XCTAssertEqual(runs.map(\.song), [1, 2, 3, 4, 5])
        XCTAssertEqual(runs.dropFirst().map(\.frame), [0, 0, 0, 0], "\(runs.map { "song \($0.song) \($0.frame) at \($0.at)" }) \(player.states)")
        XCTAssertEqual(runs.dropFirst().map(\.count), [48_000, 100_001, 30_011, 70_000])
        player.checkEverySample()
        report(player, "album")
    }

    /// The second press comes before the first one's fade has reached the speaker. Removing the playing song and undoing do
    /// the same: they stop and start at once.
    func testTwoPressesInARowDoNotClick() async throws {
        let songs = try songs([120_000, 120_000, 120_000], albums: 9)
        for name in ["stop and play", "pause and next", "pause and seek", "remove the playing song"] {
            let player = try await OfflinePhone(songs: songs, in: folder)
            defer { player.close() }
            let controller = player.controller
            controller.pauseFadeMilliseconds = 120
            await player.listen(22_000)
            await player.letReaderCatchUp()
            switch name {
            case "stop and play":
                controller.stopPlayback()
                await controller.playQueueIndex(1)
            case "pause and next":
                controller.pausePlayback()
                await controller.nextTrack()
            case "pause and seek":
                controller.pausePlayback()
                controller.seek(to: 1.013)
                try await Task.sleep(for: .milliseconds(30))
                controller.resumePlayback()
            default:
                controller.removeQueueItem(at: [0])
                try await Task.sleep(for: .milliseconds(30))
            }
            await player.settle()
            await player.listen(20_000)
            player.checkSteps(below: 0.02)
            XCTAssertGreaterThan(player.left.suffix(4_800).max() ?? 0, 0.4, "\(name): nothing is heard")
            report(player, name)
        }
    }

    /// A call stops the output at once, in the middle of a wave, so nothing empties the sound buffer meanwhile.
    func testManyJumpsDuringACallLoseNothing() async throws {
        let player = try await OfflinePhone(songs: try songs([130_000]), in: folder)
        defer { player.close() }
        let controller = player.controller
        await player.listen(20_000)
        try await Task.sleep(for: .milliseconds(100)) // The buffer is full.
        player.stopOutputAsACallDoes()
        for step in 0..<40 {
            controller.seek(to: 0.2 + Double(step) * 0.02)
            try await Task.sleep(for: .milliseconds(4))
        }
        try await Task.sleep(for: .milliseconds(50))
        let start = player.left.count
        controller.resumePlayback()
        await player.listen(40_000)
        let run = try XCTUnwrap(player.runs().last { $0.at >= start })
        XCTAssertLessThanOrEqual(run.at - start, 1_200, "\(run) \(player.states)")
        XCTAssertEqual(run.frame - (run.at - start), 47_040, "\(run)")
        XCTAssertGreaterThanOrEqual(run.end, start + 40_000, "\(run)")
        report(player, "call")
    }

    /// The output stood still in the middle of a wave, and Play went on there at full level.
    func testMusicFadesInAgainAfterACall() async throws {
        let player = try await OfflinePhone(songs: try songs([130_000]), in: folder)
        defer { player.close() }
        await player.listen(20_000)
        player.blockFrames = 64
        for _ in 0..<40 where abs(player.left.last ?? 0) < 0.4 { await player.listen(64) }
        XCTAssertGreaterThanOrEqual(abs(player.left.last ?? 0), 0.4)
        player.stopOutputAsACallDoes()
        let start = player.left.count
        player.controller.resumePlayback()
        await player.listen(4_800)
        XCTAssertLessThan(player.left[start..<(start + 16)].map { abs($0) }.max() ?? 1, 0.02)
        XCTAssertGreaterThan(player.left[start...].max() ?? 0, 0.4)
        report(player, "call")
    }

    func testAnotherSpeedStaysAtThePlaceThatIsHeard() async throws {
        let songs = try songs([130_000])
        let player = try await OfflinePhone(songs: songs, in: folder)
        defer { player.close() }
        let engine = player.controller.engine
        for (rate, practice) in [(2.0, false), (1.0, false), (0.5, false), (1.0, false), (0.5, true)] {
            await player.listen(8_000)
            let place = engine.currentPlaybackTimeSeconds
            if practice {
                _ = try await engine.applyDrive(PracticeDrive(rate: rate))
            } else {
                player.controller.playbackRate = rate
            }
            XCTAssertEqual(engine.currentPlaybackTimeSeconds, place, accuracy: 0.001, "speed \(rate)")
            for _ in 0..<2_000 where engine.renderContext?.isPlayingFlag.load(ordering: .acquiring) != true {
                try await Task.sleep(for: .milliseconds(1))
            }
        }
        report(player, "speed")
    }

    /// The next song is decoded two to three seconds ahead, so it is heard although Repeat One has been switched on.
    func testRepeatOneInTheLastSecondsKeepsTheQueueAtTheSongThatIsHeard() async throws {
        let songs = try songs([60_000, 60_000, 60_000], albums: 9)
        let player = try await OfflinePhone(songs: songs, in: folder)
        defer { player.close() }
        let controller = player.controller
        for _ in 0..<2_000 where controller.engine.decoderStream?.currentTrack.id != songs[1].track.id {
            try await Task.sleep(for: .milliseconds(1))
        }
        controller.repeatMode = .one
        await player.listen(80_000)
        await player.checkWhatIsShown()
        report(player, "repeat one")
        XCTAssertEqual(controller.currentTrack?.id, songs[1].track.id)
        XCTAssertEqual(controller.currentQueueIndex, 1)
    }

    /// The first piece after a jump or skip lasts less than a tenth of a second. The rest has to be there by then, also when
    /// the device takes large blocks as it does with a locked screen.
    func testNoHoleFollowsAJumpOrSkip() async throws {
        let songs = try songs([130_000, 130_000, 130_000], albums: 9)
        let player = try await OfflinePhone(songs: songs, in: folder)
        defer { player.close() }
        player.blockFrames = 4_096
        for name in ["seek", "next", "seek again"] {
            await player.listen(30_000)
            try await Task.sleep(for: .milliseconds(250)) // The buffer is full.
            if name == "next" {
                await player.controller.nextTrack()
            } else {
                player.controller.seek(to: 0.3)
            }
            for _ in 0..<2_000 where player.controller.engine.renderContext?.isPlayingFlag.load(ordering: .acquiring) != true {
                try await Task.sleep(for: .milliseconds(1))
            }
            try await Task.sleep(for: .milliseconds(40))
            // Two blocks as fast as a phone takes them.
            let start = player.left.count
            for _ in 0..<2 {
                player.takeBlock()
                try await Task.sleep(for: .milliseconds(40))
            }
            let silent = player.right[(start + 480)...].filter { $0 == 0 }.count
            XCTAssertEqual(silent, 0, "\(name): frames of silence in the middle of the music")
        }
        player.checkSteps(below: 0.02)
        report(player, "jump")
    }

    /// At 384 kHz the music put in after a jump lasts 0.17 seconds, and the reader slept for 0.2. Then a hole was heard.
    func testTheReaderLooksOftenUntilAJumpIsHeard() async throws {
        let player = try await OfflinePhone(songs: try songs([130_000]), in: folder)
        defer { player.close() }
        let engine = player.controller.engine
        await player.listen(20_000)
        try await Task.sleep(for: .milliseconds(250)) // The buffer is full.
        player.controller.seek(to: 0.3)
        for _ in 0..<2_000 where engine.renderContext?.isPlayingFlag.load(ordering: .acquiring) != true {
            try await Task.sleep(for: .milliseconds(1))
        }
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(engine.renderContext?.ringBuffer.isFlushPending, true, "Nobody has taken a block since")
        let before = engine.decodeLoopWaitWakeupsForTesting
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertGreaterThan(engine.decodeLoopWaitWakeupsForTesting - before, 6)
    }

    private func holdTheMainThread(_ seconds: Double) { Thread.sleep(forTimeInterval: seconds) }

    /// At another speed the time-scaler kept all of the first piece after a jump, and the device found an empty buffer.
    func testAJumpAtAnotherSpeedBringsMusicAtOnce() async throws {
        let player = try await OfflinePhone(songs: try songs([130_000]), in: folder)
        defer { player.close() }
        let controller = player.controller, engine = controller.engine
        for (rate, keepsPitch) in [(1.0, true), (1.25, true), (0.5, true), (2.0, true), (2.0, false)] {
            controller.preservePitch = keepsPitch
            controller.playbackRate = rate
            await player.listen(20_000)
            await player.letReaderCatchUp()
            let ring = try XCTUnwrap(engine.renderContext?.ringBuffer)
            controller.seek(to: 0.4)
            // The reader has jumped, but the app has not heard of it yet, so nothing but the first piece can be there.
            for _ in 0..<500 where !ring.isFlushPending { holdTheMainThread(0.001) }
            holdTheMainThread(0.1)
            XCTAssertTrue(ring.isFlushPending)
            XCTAssertGreaterThan(ring.availableToRead, 1_900, "speed \(rate)")
            await player.settle()
        }
        report(player, "speed")
    }

    /// The first piece of a song was read at one setting and the rest at another. What the time-scaler still held of the first
    /// piece was dropped, and the music jumped by 70 ms with a click.
    func testSpeedChangedWhileASongOpensLosesNothing() async throws {
        let player = try await OfflinePhone(songs: try songs([100_000, 130_000]), in: folder)
        defer { player.close() }
        let controller = player.controller, engine = controller.engine
        controller.playbackRate = 0.8
        await player.listen(20_000)
        await player.letReaderCatchUp()
        let ring = try XCTUnwrap(engine.renderContext?.ringBuffer)
        engine.securityScopedAccessResolver = { _ in
            if !Thread.isMainThread { Thread.sleep(forTimeInterval: 0.03) }
            return nil
        }
        player.press("tap 1") { await controller.playQueueIndex(1) }
        for _ in 0..<2_000 where engine.status != .loading { try await Task.sleep(for: .milliseconds(1)) }
        for _ in 0..<500 where !ring.isFlushPending { holdTheMainThread(0.001) }
        holdTheMainThread(0.1)
        controller.preservePitch = false
        await player.settle()
        await player.listen(30_000)
        player.checkSteps(below: 0.09)
        report(player, "pitch")
    }

    /// The two songs are mixed already when another one is put next, when the next one is taken out or when Repeat One is
    /// switched on. After a jump back that counts. With Repeat One the repeat may be in the buffer already, and it follows
    /// again after the jump.
    func testAJumpBackOutOfACrossfadeFollowsTheQueue() async throws {
        for change in ["another song next", "another song that opens slowly", "the next song taken out", "repeat one", "repeat one read ahead"] {
            let songs = try songs([125_000, 90_000, 80_000])
            let player = try await OfflinePhone(songs: songs, in: folder)
            defer { player.close() }
            let controller = player.controller, engine = controller.engine
            let isJumpDone = DispatchSemaphore(value: 0)
            if change == "repeat one read ahead" {
                for _ in 0..<2 { controller.cycleRepeatMode() } // off, all, one
                for _ in 0..<2_000 where engine.decoderStream?.preloadedNextTrack?.id != songs[0].track.id {
                    try await Task.sleep(for: .milliseconds(1))
                }
                XCTAssertEqual(engine.decoderStream?.currentTrack.id, songs[0].track.id)
                for _ in 0..<400 where engine.decoderStream?.preloadedNextTrack != nil { await player.listen(512) }
            } else {
                for _ in 0..<2_000 where engine.decoderStream?.preloadedNextTrack == nil { try await Task.sleep(for: .milliseconds(1)) }
                controller.crossfadeDurationSeconds = 1
                controller.crossfadeEnabled = true
                // This device plays faster than time, so the reader is woken for every block and stops inside the crossfade.
                for _ in 0..<200 where engine.decoderStream?.isCrossfading != true {
                    await player.listen(512)
                    engine.signalDecodeWake()
                    try await Task.sleep(for: .milliseconds(2))
                }
                XCTAssertEqual(engine.decoderStream?.isCrossfading, true, change)
            }
            switch change {
            case "another song next": controller.enqueueNext([songs[2].track])
            case "another song that opens slowly":
                // It is open only after crossfade was switched off and the jump is done. It must not switch crossfade on again.
                engine.securityScopedAccessResolver = { _ in
                    _ = isJumpDone.wait(timeout: .now() + 10)
                    return nil
                }
                controller.enqueueNext([songs[2].track])
            case "the next song taken out": controller.removeQueueItem(at: [1])
            case "repeat one": for _ in 0..<2 { controller.cycleRepeatMode() }
            default: break
            }
            try await Task.sleep(for: .milliseconds(30))
            controller.crossfadeEnabled = false
            engine.securityScopedAccessResolver = nil
            let from = player.left.count
            controller.seek(to: 0.5)
            await player.settle()
            isJumpDone.signal()
            let expected = songs[change.hasPrefix("repeat one") ? 0 : 2]
            for _ in 0..<2_000 where engine.decoderStream?.preloadedNextTrack?.id != expected.track.id {
                try await Task.sleep(for: .milliseconds(1))
            }
            await player.listen(125_000)
            let runs = player.runs().filter { $0.at >= from + 3_000 && $0.count > 3_000 }
            let follows = try XCTUnwrap(runs.first { $0.frame == 0 }, "\(change): \(runs)")
            XCTAssertEqual(follows.song, expected.number, "\(change): \(runs)")
            XCTAssertTrue(player.runs().contains { $0.end == follows.at }, "\(change): a gap before the song, \(player.runs())")
            report(player, change)
        }
    }

    /// Any change of the queue, and switching crossfade off, reaches the decoder while two songs are already mixed.
    func testAFadeThatHasBegunIsFinished() throws {
        let songs = try songs([96_000, 96_000])
        for change in ["nothing", "crossfade off", "next song opened again", "no next song", "stop at the end"] {
            let stream = MobileGaplessDecoderStream(
                track: songs[0].track, decoder: try AudioDecoderFactory.open(track: songs[0].track), outputSampleRate: 48_000,
                crossfadeEnabled: true, crossfadeDurationSeconds: 0.5
            )
            defer { stream.close() }
            var other = songs[1].track
            other.album = "Another album"
            stream.setPreloadedNext(track: other, decoder: try AudioDecoderFactory.open(track: other))
            var left: [Float] = []
            var l = [Float](repeating: 0, count: 4_000), r = l
            while true {
                let block = try stream.readStereoFrames(left: &l, right: &r, maxFrames: 4_000)
                left += l.prefix(block.frames)
                if left.count == 84_000 {
                    switch change {
                    case "crossfade off": stream.updateCrossfade(enabled: false, durationSeconds: 0.5)
                    case "next song opened again": stream.setPreloadedNext(track: other, decoder: try AudioDecoderFactory.open(track: other))
                    case "no next song": stream.clearPreloadedNext()
                    case "stop at the end": stream.setStopAtEndOfCurrentTrack(true, fadeOutSeconds: 0)
                    default: break
                    }
                }
                if block.reachedEOF || block.frames == 0 { break }
            }
            XCTAssertEqual(left.count, 2 * 96_000 - 24_000, change)
            let step = zip(left, left.dropFirst()).map { abs($1 - $0) }.max() ?? 1
            XCTAssertLessThan(step, 0.02, "\(change): a click")
            XCTAssertTrue(left.suffix(72_000).elementsEqual(songs[1].left.suffix(72_000)), "\(change): the next song is not heard as it is")
        }
    }

    func testAnyOrderOfButtonsKeepsEverySampleAndTheRightSongOnScreen() async throws {
        for round in rounds(3) {
            var random = RepeatableRandom(UInt64(round))
            let songs = try (1...(3 + random.below(5))).map { number in
                let frames = 9_000 + random.below(110_000)
                // Some files are shorter than they say, and some are no music at all.
                return try MarkedSong(
                    number: number, frames: frames, album: "Album \(number / 2)", promised: random.chance(15) ? frames + 30_000 : nil,
                    isDamaged: number > 1 && random.chance(10), in: folder
                )
            }
            let player = try await OfflinePhone(songs: songs, in: folder)
            defer { player.close() }
            if random.chance(30) {
                // A slow disk: the next song is ready late, or too late.
                let delay = Double(random.below(50)) / 1_000
                player.controller.engine.securityScopedAccessResolver = { _ in
                    if !Thread.isMainThread { Thread.sleep(forTimeInterval: delay) }
                    return nil
                }
            }
            player.controller.repeatMode = random.pick([.off, .all, .all, .one])
            player.controller.pauseFadeMilliseconds = random.pick([12, 35, 120])
            player.pollsEvery = random.pick([4_800, 4_800, 36_000])
            for _ in 0..<30 {
                press(player, songs: songs, random: &random)
                player.blockFrames = random.pick([128, 512, 1_024, 4_096])
                switch random.below(4) {
                case 0: break
                case 1: await player.listen(random.below(1_500))
                case 2: await player.listen(random.below(60_000))
                default: await player.checkWhatIsShown()
                }
                await player.letReaderCatchUp()
            }
            await player.settle()
            await player.checkWhatIsShown()
            player.checkEverySample()
            player.checkSteps(below: 0.02)
            report(player, "round \(round)")
        }
    }

    /// Crossfades, speed, equalizer and the rest change the samples, but never with a click, and the right song is shown.
    func testEffectsAndCrossfadesNeverClick() async throws {
        for round in rounds(2) {
            var random = RepeatableRandom(UInt64(10_000 + round))
            let songs = try songs((0..<5).map { _ in 30_000 + random.below(90_000) })
            let player = try await OfflinePhone(songs: songs, in: folder)
            defer { player.close() }
            let controller = player.controller
            controller.repeatMode = random.pick([.off, .all, .all])
            controller.crossfadeDurationSeconds = random.pick([0.5, 1, 4])
            controller.crossfadeEnabled = random.chance(70)
            for _ in 0..<25 {
                switch random.below(12) {
                case 0:
                    let rate = random.pick([0.5, 0.8, 1, 1, 1.25, 2])
                    player.press("speed \(rate)") { controller.playbackRate = rate }
                case 1:
                    player.press("pitch") { controller.preservePitch.toggle() }
                case 2:
                    var settings = EQSettings.flat
                    settings.isEnabled = random.chance(70)
                    settings.graphicGainsDb = settings.graphicGainsDb.map { _ in Double(random.below(13)) - 8 }
                    settings.crossfeedPreset = random.pick([.off, .default])
                    player.press("equalizer") { [settings] in controller.engine.applyEQSettings(settings) }
                case 3:
                    var settings = StereoMatrixSettings()
                    settings.isEnabled = random.chance(60)
                    settings.balance = random.pick([-0.5, 0, 0.7])
                    player.press("balance") { [settings] in controller.stereoMatrixSettings = settings }
                case 4:
                    player.press("crossfade") { controller.crossfadeEnabled.toggle() }
                case 5:
                    player.press("loop") {
                        controller.setABLoopStart()
                        controller.setABLoopEnd(at: controller.currentTime + 0.4)
                    }
                case 6:
                    player.press("no loop") { controller.clearABLoop() }
                default:
                    press(player, songs: songs, random: &random)
                }
                player.blockFrames = random.pick([128, 512, 1_024, 4_096])
                await player.listen(random.below(24_000))
                await player.letReaderCatchUp()
            }
            await player.settle()
            player.checkSteps(below: 0.09)
            XCTAssertTrue(player.left.allSatisfy(\.isFinite))
            report(player, "round \(round)")
        }
    }

    private func press(_ player: OfflinePhone, songs: [MarkedSong], random: inout RepeatableRandom) {
        let controller = player.controller
        let count = controller.queue.count
        switch random.below(18) {
        case 0:
            let index = random.below(songs.count)
            player.press("play \(index + 1)") { await controller.play(tracks: songs.map(\.track), startingAt: index) }
        case 1, 2:
            player.press("next") { await controller.nextTrack() }
        case 3:
            player.press("previous") { await controller.previousTrack() }
        case 4, 5, 6:
            let part = random.pick([0, 0.2, 0.5, 0.8, 0.97, 0.999, 1, 1.4])
            player.press("seek \(part)") { controller.seek(to: part * controller.duration) }
        case 7, 8:
            player.press("play or pause") { controller.togglePlayPause() }
        case 9:
            player.press("headphones out") { controller.engine.handleRouteChangeNotification(reasonRaw: 2) }
            if random.chance(70) { player.press("play again") { controller.resumePlayback() } }
        case 10:
            player.press("call") { controller.engine.handleInterruptionNotification(typeRaw: 1, optionsRaw: nil) }
            let resumes: UInt = random.chance(80) ? 1 : 0
            player.after(random.below(30_000)) { controller.engine.handleInterruptionNotification(typeRaw: 0, optionsRaw: resumes) }
        case 11:
            let song = random.pick(songs)
            let next = random.chance(50)
            player.press("add song \(song.number) \(next ? "next" : "last")") {
                if next { controller.enqueueNext([song.track]) } else { controller.enqueueLast([song.track]) }
            }
        case 12:
            guard count > 2 else { return }
            let index = random.below(count)
            player.press("remove \(index)") { controller.removeQueueItem(at: [index]) }
        case 13:
            guard count > 1 else { return }
            let from = random.below(count), to = random.below(count + 1)
            player.press("move \(from) to \(to)") { controller.moveQueueItem(from: [from], to: to) }
        case 14:
            player.press("repeat") { controller.cycleRepeatMode() }
        case 15:
            player.press("undo") { controller.undoLastQueueMutation() }
        case 16:
            player.press("stop") { controller.stopPlayback() }
            player.press("play after stop") { controller.resumePlayback() }
        default:
            guard count > 0 else { return }
            let index = random.below(count)
            player.press("tap \(index)") { await controller.playQueueIndex(index) }
        }
    }
}

struct RepeatableRandom: RandomNumberGenerator {
    private var state: UInt64
    init(_ seed: UInt64) {
        state = seed
        state = next() // Neighbouring seeds would otherwise give the same numbers, only shifted by one.
    }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
    mutating func below(_ limit: Int) -> Int { limit <= 0 ? 0 : Int(next() % UInt64(limit)) }
    mutating func chance(_ percent: Int) -> Bool { below(100) < percent }
    mutating func pick<T>(_ items: [T]) -> T { items[below(items.count)] }
}

/// A song that says of every sample which song it belongs to and where in it.
/// Left: a tone that starts and ends at zero, so that a cut shows as a jump. Right: song number and frame number.
struct MarkedSong {
    static let frameBits = 17
    static let scale = Float(1 << 23)
    static let sampleRate = 48_000

    let number: Int
    let track: Track
    let left: [Float]
    var frames: Int { left.count }

    static func right(song: Int, frame: Int) -> Float { Float(song << frameBits | frame) / scale }

    /// - Parameter promised: the length the file claims, if it is another one.
    init(number: Int, frames: Int, album: String, promised: Int? = nil, isDamaged: Bool = false, in folder: URL) throws {
        precondition(number >= 1 && frames < 1 << Self.frameBits)
        self.number = number
        let cycles = max(1, (Double(60 + number * 3) * Double(frames) / Double(Self.sampleRate)).rounded())
        let step = 2 * Double.pi * cycles / Double(frames)
        left = (0..<frames).map { Float(0.5 * sin(step * Double($0))) }
        var samples = [Float](repeating: 0, count: frames * 2)
        for frame in 0..<frames {
            samples[frame * 2] = left[frame]
            samples[frame * 2 + 1] = Self.right(song: number, frame: frame)
        }
        func little(_ value: Int, _ bytes: Int) -> [UInt8] { (0..<bytes).map { UInt8(truncatingIfNeeded: value >> ($0 * 8)) } }
        let claimed = (promised ?? frames) * 8
        var file = Data("RIFF".utf8)
        file += little(36 + claimed, 4)
        file += Data("WAVEfmt ".utf8)
        file += little(16, 4) + little(3, 2) + little(2, 2) + little(Self.sampleRate, 4)
        file += little(Self.sampleRate * 8, 4) + little(8, 2) + little(32, 2)
        file += Data("data".utf8)
        file += little(claimed, 4)
        file += samples.withUnsafeBytes { Data($0) }
        if isDamaged { file = Data(repeating: 0x55, count: 4_000) }
        let url = folder.appendingPathComponent("song-\(number).wav")
        try file.write(to: url)
        track = Track(
            filePath: url.path, format: .wav, codecName: "WAV", sampleRate: Self.sampleRate, bitDepth: 32, channels: 2,
            durationSeconds: Double(promised ?? frames) / Double(Self.sampleRate), isLossless: true,
            title: "Song \(number)", artists: ["Artist"], album: album, albumArtists: ["Artist"], trackNumber: number
        )
    }
}

/// The real engine and controller of the phone, playing into memory several times faster than time passes.
/// Nothing reaches a speaker: `AVAudioEngine` is set to manual rendering and never asked for a block.
@MainActor
final class OfflinePhone {
    let controller: MobilePlaybackController
    let songs: [MarkedSong]
    private var songsByID: [UUID: MarkedSong] = [:]
    private var output: AVAudioEngine?

    private(set) var left: [Float] = []
    private(set) var right: [Float] = []
    private(set) var presses: [(name: String, at: Int)] = []
    private(set) var problems: [String] = []
    var blockFrames = 512
    /// Frames between two looks of the app at the engine: a tenth of a second, or three quarters with a locked screen.
    var pollsEvery = 4_800
    /// This device plays many times faster than time passes, so a busy machine may not have opened the next song before the
    /// buffer is empty, and then it starts anew. A real one leaves the whole song for that. With this it waits.
    var waitsForTheNextSong = false
    /// What the engine was doing, noted whenever it changes.
    private(set) var states: [String] = []
    private var lastState = ""
    private var sincePoll = 0
    private var endsOfMusic: [ClosedRange<Int>] = []
    private var wasOver = false
    /// Where the output was paused by the clock before the fade was played, because the test machine was held up. See `takeBlock`.
    private var heldUp: Set<Int> = []
    private var lastPlayed: (time: ContinuousClock.Instant, at: Int)?
    private var open = 0
    private var later: [(at: Int, work: @MainActor () -> Void)] = []
    private var shownIndex = 0
    private var isStuck = false

    init(songs: [MarkedSong], in folder: URL, startAt index: Int = 0) async throws {
        self.songs = songs
        for song in songs { songsByID[song.track.id] = song }
        let name = "SonoKeepPhonePlayer-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        controller = MobilePlaybackController(
            database: try LibraryDatabase.inMemory(), engine: MobileAudioEngine(enableAudioSession: false), musicDirectoryURL: folder,
            userDefaults: defaults, enableSystemIntegration: false
        )
        controller.replayGainSettings.mode = .off // It would lower songs without loudness tags.
        await controller.play(tracks: songs.map(\.track), startingAt: index, sourceLabel: nil, elapsedSeconds: 0, startPaused: true)
        let mirrored = Mirror(reflecting: controller.engine).children.first { $0.label == "audioEngine" }?.value
        let output = try XCTUnwrap(mirrored as? AVAudioEngine)
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: Double(MarkedSong.sampleRate), channels: 2))
        output.stop() // Preparing it has initialized it already, and then the mode cannot change (-80801).
        try output.enableManualRenderingMode(.offline, format: format, maximumFrameCount: 4_096)
        self.output = output
        press("play") { [controller] in controller.resumePlayback() }
        await settle()
    }

    func close() { controller.stopPlayback() }

    func stopOutputAsACallDoes() {
        output?.pause()
        controller.engine.handleInterruptionNotification(typeRaw: 1, optionsRaw: nil)
    }

    func problem(_ text: String) { problems.append("\(text) [at \(left.count), after \(presses.suffix(5).map { "\($0.name)@\($0.at)" })]") }

    // MARK: - The listener

    /// A button is never pressed so soon after another that the reader has not even begun to fill the buffer.
    func letReaderCatchUp() async {
        for _ in 0..<200 {
            guard controller.engine.status == .playing, let context = controller.engine.renderContext,
                  !context.decoderFinishedFlag.load(ordering: .acquiring), context.ringBuffer.availableToRead < 12_000 else { return }
            try? await Task.sleep(for: .milliseconds(1))
        }
    }

    func press(_ name: String, _ work: @escaping @MainActor () async -> Void) {
        presses.append((name, left.count))
        open += 1
        Task { @MainActor in
            await letReaderCatchUp()
            await work()
            open -= 1
        }
    }

    /// Something that happens by itself a little later.
    func after(_ frames: Int, _ work: @escaping @MainActor () -> Void) { later.append((left.count + frames, work)) }

    /// Lets the device play `frames` more, or as long as anything can still be playing.
    func listen(_ frames: Int) async {
        let target = left.count + frames
        var idle = 0
        while left.count < target, !isStuck {
            idle = await renderBlock() ? 0 : idle + 1
            if idle > 0 { try? await Task.sleep(for: .milliseconds(1)) }
            if idle > 20, open == 0, later.isEmpty, controller.engine.status != .playing, controller.engine.status != .loading { return }
            if idle > 8_000 {
                isStuck = true
                problem("no sound any more: \(controller.engine.status), \(controller.playbackStatus), \(shownSong), \(open) presses open")
            }
        }
    }

    /// Waits until everything asked for has been done.
    func settle() async {
        for _ in 0..<8_000 where open > 0 || controller.engine.status == .loading { try? await Task.sleep(for: .milliseconds(1)) }
        if open > 0 || controller.engine.status == .loading { problem("still \(controller.engine.status) with \(open) presses open") }
    }

    /// - Returns: whether the device has taken a block.
    private func renderBlock() async -> Bool {
        while let index = later.firstIndex(where: { $0.at <= left.count || output?.isRunning != true }) { later.remove(at: index).work() }
        await Task.yield()
        guard output?.isRunning == true, let context = controller.engine.renderContext else { return false }
        let state = "\(controller.engine.status) \(shownSong)\(context.decoderFinishedFlag.load(ordering: .acquiring) ? ", reader finished" : "")"
        if state != lastState {
            lastState = state
            states.append("\(state)@\(left.count), \(context.ringBuffer.availableToRead) buffered")
        }
        // Faster than time, so the device waits for the reader instead of playing silence.
        if controller.engine.status == .playing, context.isPlayingFlag.load(ordering: .acquiring), !(context.ringBuffer.isFlushPending && context.ringBuffer.availableToWrite < 16_384),
           !context.decoderFinishedFlag.load(ordering: .acquiring), context.ringBuffer.availableToRead < blockFrames + 1_024 { return false }
        if waitsForTheNextSong, controller.engine.status == .playing, let stream = controller.engine.decoderStream,
           stream.preloadedNextTrack == nil, stream.currentTrack.id != songs.last?.track.id,
           context.ringBuffer.availableToRead < 14_400 { return false }
        takeBlock()
        if !context.isPlayingFlag.load(ordering: .acquiring) || controller.engine.status == .loading {
            // What is heard while a song opens or a place is sought depends on real time. This is three times as fast.
            try? await Task.sleep(for: .microseconds(blockFrames * 7))
        }
        return true
    }

    /// One block for the device, whether the reader is ready or not.
    func takeBlock() {
        guard let context = controller.engine.renderContext else { return }
        // After a pause the engine gives the fade 190 ms more than it lasts, by the clock, and then pauses the output. A device plays
        // on meanwhile. A test machine that was held up that long has not, and the music comes back in the middle of the fade.
        let fade = controller.pauseFadeMilliseconds
        let now = ContinuousClock.now
        if let last = lastPlayed, now - last.time >= .milliseconds(Int(fade) + 190),
           Double(left.count - last.at) < fade / 1_000 * Double(MarkedSong.sampleRate) { heldUp.insert(left.count) }
        if context.isPlayingFlag.load(ordering: .acquiring) { lastPlayed = (now, left.count + blockFrames) }
        var l = [Float](repeating: 0, count: blockFrames), r = l
        sincePoll += blockFrames
        l.withUnsafeMutableBufferPointer { l in
            r.withUnsafeMutableBufferPointer { r in
                if sincePoll >= pollsEvery, controller.engine.status == .playing {
                    sincePoll = 0
                    controller.engine.renderWaveMTestingBlock(left: l.baseAddress!, right: r.baseAddress!, frameCount: blockFrames)
                } else {
                    context.render(left: l.baseAddress!, right: r.baseAddress!, frameCount: blockFrames)
                }
            }
        }
        // At another speed or with an equalizer the last wave of the music does not end at zero, and the filters remember it.
        let isOver = context.decoderFinishedFlag.load(ordering: .acquiring) && context.ringBuffer.availableToRead == 0
        if isOver || wasOver { endsOfMusic.append(left.count...(left.count + blockFrames)) }
        wasOver = isOver || (wasOver && l.allSatisfy { $0 == 0 })
        left += l
        right += r
    }

    // MARK: - What is shown

    private var shownSong: String { controller.currentTrack.flatMap { songsByID[$0.id] }.map { "song \($0.number)" } ?? "nothing" }

    /// What the file really holds, in seconds.
    var lengthOfShownSong: Double {
        Double(controller.currentTrack.flatMap { songsByID[$0.id] }?.frames ?? 0) / Double(MarkedSong.sampleRate)
    }

    /// While music plays, the song on screen is the one that sounds, it is the current one of the queue, and the position is right.
    func checkWhatIsShown() async {
        await settle()
        let start = left.count
        while !isStuck {
            await listen(blockFrames)
            guard controller.engine.status == .playing else { return }
            guard let here = left.isEmpty ? nil : place(of: left.count - 1) else { continue }
            let shown = controller.currentTrack.flatMap { songsByID[$0.id] }?.number ?? 0
            let position = controller.engine.currentPlaybackTimeSeconds * Double(MarkedSong.sampleRate)
            let index = controller.currentQueueIndex
            var queued = controller.queue.indices.contains(index) ? songsByID[controller.queue[index].id]?.number ?? 0 : 0
            // A song taken out of the queue in the last seconds before it is in the sound buffer already.
            if !controller.queue.contains(where: { $0.id == controller.currentTrack?.id }) { queued = shown }
            // A start in the first ten milliseconds of a song plays it from the beginning.
            if shown == here.song, abs(position - Double(here.frame + 1)) <= 480, queued == shown { return }
            // The app looks at the engine now and then only, and after a short song once more.
            if left.count > start + 3 * pollsEvery + 20_000 {
                problem("song \(here.song) frame \(here.frame) sounds, song \(shown) at \(Int(position)) is shown, song \(queued) is current in the queue")
                return
            }
        }
    }

    // MARK: - What was heard

    struct Run { var song: Int; var frame: Int; var at: Int; var count: Int
        var end: Int { at + count }
        var lastFrame: Int { frame + count - 1 }
    }

    /// Song and frame of a sample that reached the device unchanged.
    func place(of index: Int) -> (song: Int, frame: Int)? {
        let value = Double(right[index]) * Double(MarkedSong.scale)
        let whole = value.rounded()
        guard whole >= Double(1 << MarkedSong.frameBits), whole < 8_388_608, abs(value - whole) < 0.02 else { return nil }
        let song = Int(whole) >> MarkedSong.frameBits, frame = Int(whole) & (1 << MarkedSong.frameBits - 1)
        guard songs.indices.contains(song - 1), frame < songs[song - 1].frames, songs[song - 1].left[frame] == left[index] else { return nil }
        return (song, frame)
    }

    /// Stretches of one song that reached the device unchanged, sample after sample.
    func runs() -> [Run] {
        var runs: [Run] = []
        var index = 0
        while index < left.count {
            guard let start = place(of: index) else { index += 1; continue }
            var run = Run(song: start.song, frame: start.frame, at: index, count: 1)
            while run.end < left.count, let next = place(of: run.end), next.song == run.song, next.frame == run.lastFrame + 1 { run.count += 1 }
            runs.append(run)
            index = run.end
        }
        return runs
    }

    private func wasPressed(_ from: Int, _ to: Int) -> Bool { presses.contains { $0.at >= from && $0.at <= to } }

    /// Checks sample by sample that nothing was lost, repeated or cut hard.
    func checkEverySample() {
        let runs = runs()
        for (before, here) in zip(runs, runs.dropFirst()) {
            let isAtEnd = before.lastFrame == songs[before.song - 1].frames - 1
            if here.at == before.end {
                if !(isAtEnd && here.frame == 0) {
                    problems.append("song \(before.song) frame \(before.lastFrame) is followed by song \(here.song) frame \(here.frame) at \(here.at)")
                }
            } else if !isAtEnd, !wasPressed(before.end - 40_000, here.at) {
                problems.append("""
                    the sound changes at \(before.end) after song \(before.song) frame \(before.lastFrame), until song \(here.song) \
                    frame \(here.frame) at \(here.at), and nobody asked
                    """)
            }
        }
    }

    /// The largest jump between two neighbouring samples.
    func checkSteps(below limit: Float) {
        var best: (step: Float, at: Int) = (0, 0)
        for index in left.indices.dropFirst() {
            let step = abs(left[index] - left[index - 1])
            if step > limit, left[index] == 0 || left[index - 1] == 0, endsOfMusic.contains(where: { $0.contains(index) }) { continue }
            // It begins again at silence. Any other jump counts there too.
            if step > limit, heldUp.contains(index), abs(left[index]) < 0.001 { continue }
            if step > best.step || !step.isFinite { best = (step, index) }
        }
        guard best.step > limit else { return }
        let near = presses.filter { $0.at > best.at - 40_000 && $0.at < best.at + 5_000 }.map { "\($0.name)@\($0.at)" }
        let around = runs().filter { $0.end > best.at - 12_000 && $0.at < best.at + 8_000 }
            .map { "song \($0.song) \($0.frame)...\($0.lastFrame) at \($0.at)" }
        let samples = left[max(0, best.at - 2)...min(left.count - 1, best.at + 1)].map { String(format: "%.3f", Double($0)) }
        problems.append("a click of \(best.step) at \(best.at), \(samples), heard \(around), near \(near)")
    }
}

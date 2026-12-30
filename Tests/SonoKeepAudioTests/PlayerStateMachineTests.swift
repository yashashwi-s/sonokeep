import Foundation
import XCTest
@testable import SonoKeepAudio
@testable import SonoKeepCore

/// Presses the player's buttons in random, repeatable order and listens to every sample that comes out.
///
/// `SONOKEEP_PLAYER_ROUNDS` runs more rounds, `SONOKEEP_PLAYER_START` starts from another round.
@MainActor
final class PlayerStateMachineTests: XCTestCase {
    private var folder: URL!

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("SonoKeepPlayer-\(UUID().uuidString)")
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

    private func songs(_ lengths: [Int], sampleRate: Int = 44_100) throws -> [CountedSong] {
        try lengths.enumerated().map {
            try CountedSong(number: $0.offset + 1, frames: $0.element, album: "Album \($0.offset / 2)", sampleRate: sampleRate, in: folder)
        }
    }

    private func report(_ player: OfflinePlayer, _ label: String, file: StaticString = #filePath, line: UInt = #line) {
        for problem in player.problems.prefix(6) { XCTFail("\(label): \(problem)", file: file, line: line) }
        if player.problems.count > 6 { XCTFail("\(label): and \(player.problems.count - 6) more", file: file, line: line) }
    }

    /// The simple case first: an album from start to end is its files, one after the other.
    func testAnAlbumIsHeardSampleBySample() async throws {
        let songs = try songs([60_000, 44_100, 100_001, 30_011, 70_000])
        let player = OfflinePlayer(songs: songs)
        defer { player.close() }
        await player.play(songs)
        await player.listen(400_000)
        XCTAssertEqual(player.engine.status, .stopped)
        XCTAssertEqual(player.finished.map(\.song), [1, 2, 3, 4, 5])
        let runs = player.runs()
        XCTAssertEqual(runs.map(\.song), [1, 2, 3, 4, 5])
        // The first song fades in, the others follow without a gap.
        XCTAssertEqual(runs.dropFirst().map(\.frame), [0, 0, 0, 0])
        XCTAssertEqual(runs.dropFirst().map(\.count), [44_100, 100_001, 30_011, 70_000])
        XCTAssertTrue(player.left[(runs.last?.end ?? 0)...].allSatisfy { $0 == 0 })
        player.checkEverySample()
        report(player, "album")
    }

    /// ReplayGain in the mode Auto: songs of an album keep the levels of the album, one that stands alone has its own from
    /// its first sample on. The Mac played everything at the level of the album.
    func testASingleSongBetweenAlbumsHasItsOwnLevel() async throws {
        for crossfade in [0, 0.4] {
            var songs = try songs([80_000, 80_000, 80_000, 80_000])
            let gains: [(track: Double, album: Double)] = [(-3, -9), (-15, -9), (-12, -2), (-4, -8)]
            for index in songs.indices {
                songs[index].track.replayGainTrackDb = gains[index].track
                songs[index].track.replayGainAlbumDb = gains[index].album
            }
            let player = OfflinePlayer(songs: songs)
            defer { player.close() }
            player.engine.replayGainSettings = ReplayGainSettings(mode: .auto, preampDb: 0, preventClipping: false)
            player.engine.crossfadeSeconds = crossfade
            player.engine.skipCrossfadeOnConsecutiveAlbumTracks = false
            player.playsInAlbum = [1: true, 2: true, 3: false, 4: true]
            await player.play(songs)
            await player.listen(400_000)
            XCTAssertEqual(player.finished.map(\.song), [1, 2, 3, 4])
            guard player.finished.count == 4 else { return }
            for (index, wanted) in [-9.0, -9, -12, -8].enumerated() {
                // Without the overlaps, in pieces of more than one wave of the tone.
                let overlap = Int(crossfade * 44_100)
                let start = (index == 0 ? 4_096 : player.finished[index - 1].at) + overlap
                let end = player.finished[index].at - 1_024 - overlap
                for piece in stride(from: start, to: end - 1_600, by: 1_600) {
                    let peak = player.left[piece..<(piece + 1_600)].map(abs).max() ?? 0
                    XCTAssertEqual(20 * log10(Double(peak) / 0.5), wanted, accuracy: 0.1, "song \(index + 1) at \(piece - start), crossfade \(crossfade)")
                }
            }
            report(player, "levels")
        }
    }

    /// The music still fades out when the next button is pressed right after Pause.
    func testAButtonPressedRightAfterPauseDoesNotClick() async throws {
        let songs = try songs([120_000, 120_000])
        let player = OfflinePlayer(songs: songs, speed: 2)
        defer { player.close() }
        player.engine.pauseFadeMilliseconds = 500
        for name in ["next", "seek", "stop", "stop and play"] {
            await player.play(songs)
            await player.listen(22_000)
            player.engine.pause()
            await player.listen(2_000)
            let start = player.left.count
            switch name {
            case "next": await player.next()
            case "seek":
                try await player.engine.seek(to: 0.7)
                player.engine.resume()
            case "stop": player.engine.stop()
            default:
                player.engine.stop()
                await player.play(songs)
            }
            await player.listen(20_000)
            let step = player.biggestStep(from: start - 1)
            XCTAssertLessThan(step.step, 0.02, "pause, then \(name): \(step.at - start) frames later")
        }
        report(player, "after pause")
    }

    /// The first press fades the music out and closes the output afterwards. The second one must not close it at once.
    func testStopPressedTwiceDoesNotClick() async throws {
        let songs = try songs([120_000, 120_000])
        let player = OfflinePlayer(songs: songs, speed: 1)
        defer { player.close() }
        player.setBlock(1_024)
        for milliseconds in [0, 0, 3, 9] {
            await player.play(songs)
            await player.listen(15_000)
            let start = player.left.count
            player.engine.stop()
            if milliseconds > 0 { try await Task.sleep(for: .milliseconds(milliseconds)) }
            player.engine.stop()
            await player.settle()
            // A closed output gives no samples at all, so the cut shows where the next song begins.
            await player.play(songs)
            await player.listen(2_000)
            let step = player.biggestStep(from: start - 1)
            XCTAssertLessThan(step.step, 0.02, "again after \(milliseconds) ms: \(step.at - start) frames later")
        }
        report(player, "stop twice")
    }

    /// The second press comes while the song before is still fading out.
    func testPressingNextTwiceOrStopRightAfterItDoesNotClick() async throws {
        let songs = try songs([120_000, 120_000, 120_000])
        let player = OfflinePlayer(songs: songs, speed: 1)
        defer { player.close() }
        player.setBlock(256)
        for name in ["next", "stop"] {
            await player.play(songs)
            await player.listen(15_000)
            let start = player.left.count
            player.run { await player.next() }
            try await Task.sleep(for: .milliseconds(7))
            if name == "next" { await player.next() } else { player.engine.stop() }
            await player.settle()
            await player.listen(9_000)
            let step = player.biggestStep(from: start - 1)
            XCTAssertLessThan(step.step, 0.02, "next, then \(name): \(step.at - start) frames later")
        }
        report(player, "twice")
    }

    func testResumeAfterASeekInPauseFadesIn() async throws {
        let songs = try songs([120_000])
        let player = OfflinePlayer(songs: songs)
        defer { player.close() }
        await player.play(songs)
        await player.listen(9_000)
        player.engine.pause()
        await player.listen(9_000)
        for seconds in [0.913, 1.507] {
            try await player.engine.seek(to: seconds)
            player.engine.resume()
            await player.listen(9_000)
            player.engine.pause()
            await player.listen(9_000)
        }
        let step = player.biggestStep()
        XCTAssertLessThan(step.step, 0.02, "at \(step.at)")
        report(player, "seek in pause")
    }

    /// A device with large buffers asks for the fade-out long after a seek or skip was pressed.
    func testSeekAndSkipDoNotClickWithLargeBuffers() async throws {
        let songs = try songs([120_000, 120_000])
        let player = OfflinePlayer(songs: songs, speed: 1)
        defer { player.close() }
        player.waitsForTheReader = false
        player.setBlock(4_096)
        await player.play(songs)
        await player.listen(9_000)
        for seconds in [1.013, 0.507] {
            try await player.engine.seek(to: seconds)
            await player.listen(13_000)
        }
        await player.next()
        await player.listen(13_000)
        let step = player.biggestStep()
        XCTAssertLessThan(step.step, 0.02, "at \(step.at)")
        XCTAssertGreaterThan(player.left.suffix(4_096).max() ?? 0, 0.4, "Nothing is heard")
        report(player, "large buffers")
    }

    func testAnyOrderOfButtonsKeepsEverySampleAndTheRightSongOnScreen() async throws {
        for round in rounds(6) {
            var random = SeededRandom(UInt64(round))
            let songs = try songs((0..<(3 + random.below(5))).map { _ in 9_000 + random.below(60_000) })
            let player = OfflinePlayer(songs: songs)
            defer { player.close() }
            player.queue.repeatMode = random.pick([.off, .all, .all, .one])
            player.engine.pauseFadeMilliseconds = random.pick([5, 35, 35, 120])
            player.command("play")
            await player.play(songs, startAt: random.below(songs.count))
            for _ in 0..<40 {
                press(player, songs: songs, random: &random)
                player.setBlock([128, 512, 1_024, 4_096][random.below(4)])
                switch random.below(4) {
                case 0: break
                case 1: await player.listen(random.below(1_500))
                case 2: await player.listen(random.below(20_000))
                default: await player.checkWhatIsShown()
                }
            }
            await player.settle()
            await player.checkWhatIsShown()
            player.checkEverySample()
            let step = player.biggestStep()
            if step.step > 0.02 {
                let near = player.commands.filter { $0.at > step.at - 12_000 && $0.at < step.at + 5_000 }.map { "\($0.name)@\($0.at)" }
                let samples = player.left[max(0, step.at - 3)...min(player.left.count - 1, step.at + 2)].map { String(format: "%.3f", $0) }
                player.problem("a click of \(step.step) at \(step.at) \(samples), pause fade \(Int(player.engine.pauseFadeMilliseconds)) ms, near \(near)")
            }
            report(player, "round \(round)")
        }
    }

    private func press(_ player: OfflinePlayer, songs: [CountedSong], random: inout SeededRandom) {
        let engine = player.engine
        switch random.below(17) {
        case 0:
            let index = random.below(songs.count)
            player.command("play \(index + 1)")
            player.run { await player.play(songs, startAt: index) }
        case 1, 2:
            player.command("next")
            player.run { await player.next() }
        case 3:
            player.command("previous")
            player.run { await player.previous() }
        case 4, 5, 6:
            let part = random.pick([0, 0.2, 0.5, 0.8, 0.97, 0.999, 1, 1.4])
            let seconds = part * engine.durationSeconds
            // While nothing plays and the engine still has another song, the app keeps the place for later.
            if engine.status == .stopped, engine.currentTrack?.id != player.queue.currentTrackID { return }
            player.command("seek \(part)")
            player.run { try? await engine.seek(to: seconds) }
        case 7, 8:
            player.command("play or pause")
            engine.togglePlayPause()
        case 9:
            player.command("resume")
            engine.resume()
        case 10:
            player.command("stop")
            engine.stop()
            let again = random.below(songs.count)
            player.run { await player.play(songs, startAt: again) }
        case 11:
            let song = random.pick(songs)
            player.command("add song \(song.number)")
            player.queue.playNext([song.track.id])
            player.preload()
        case 12:
            let count = player.queue.queue.count
            guard count > 2 else { return }
            let index = random.below(count)
            player.command("remove \(index)")
            player.queue.remove(at: index)
            player.preload()
        case 13:
            let count = player.queue.queue.count
            guard count > 1 else { return }
            player.command("move")
            player.queue.move(fromOffsets: [random.below(count)], toOffset: random.below(count + 1))
            player.preload()
        case 14:
            player.command("shuffle")
            player.queue.setShuffleMode(player.queue.shuffleMode == .off ? .tracks : .off, seed: random.next())
            player.preload()
        case 15:
            player.command("repeat")
            player.queue.repeatMode = random.pick([.off, .all, .one])
            player.preload()
        default:
            player.command("nothing buffered")
            engine.dropBufferedTransition()
        }
    }

    /// A short song between two others must not be over while a long crossfade still holds it down.
    func testAShortSongIsHeardInFullLevelInsideALongCrossfade() throws {
        func song(_ name: String, _ level: Float, _ frames: Int) throws -> Track {
            let url = folder.appendingPathComponent("\(name).wav")
            try CountedSong.floatWAV([Float](repeating: level, count: frames * 2), channels: 2, sampleRate: 44_100).write(to: url)
            return Track(filePath: url.path, format: .wav, sampleRate: 44_100, bitDepth: 32, channels: 2, title: name, album: name)
        }
        let long = try song("long", 0, 5 * 44_100), short = try song("short", 0.5, 44_100)
        let feeder = GaplessStreamFeeder(
            track: long, decoder: try AudioDecoderFactory.open(track: long), outputSampleRate: 44_100, crossfadeSeconds: 4
        )
        defer { feeder.closeAll() }
        feeder.setNext(track: short, decoder: try AudioDecoderFactory.open(track: short))
        var left = [Float](repeating: 0, count: 1_024), right = left
        var frames = 0, loud = 0
        while true {
            let block = try left.withUnsafeMutableBufferPointer { l in
                try right.withUnsafeMutableBufferPointer { r in
                    try feeder.readStereoFrames(left: l.baseAddress!, right: r.baseAddress!, maxFrames: 1_024)
                }
            }
            frames += block.frames
            loud += left.prefix(block.frames).filter { $0 > 0.49 }.count
            if block.reachedEOF || block.frames == 0 { break }
        }
        // A fade begins at the border of a block.
        XCTAssertEqual(Double(frames), 5 * 44_100 + 22_050, accuracy: 1_024, "The songs overlap by half of the short one")
        XCTAssertGreaterThan(loud, 20_000)
    }

    /// Crossfades, tempo, equalizer and a device at another rate change the samples, but never with a click.
    func testEffectsAndCrossfadesNeverClick() async throws {
        for round in rounds(4) {
            var random = SeededRandom(UInt64(1_000 + round))
            let songs = try songs((0..<5).map { _ in 30_000 + random.below(60_000) })
            let player = OfflinePlayer(songs: songs, outputRate: random.pick([0, 0, 48_000]))
            defer { player.close() }
            let engine = player.engine
            player.queue.repeatMode = .all
            engine.crossfadeSeconds = random.pick([0, 0.3, 0.8])
            engine.skipCrossfadeOnConsecutiveAlbumTracks = false
            engine.replayGainSettings.mode = random.pick([.off, .auto])
            player.command("play")
            await player.play(songs)
            for _ in 0..<25 {
                switch random.below(7) {
                case 0:
                    player.command("speed")
                    engine.playbackSpeedRate = random.pick([0.5, 0.8, 1, 1, 1.25, 2])
                case 1:
                    player.command("equalizer")
                    engine.equalizer.apply(preset: EQPreset.builtIns.randomElement(using: &random), enabled: random.chance(60))
                case 2:
                    player.command("crossfeed")
                    engine.crossfeedPreset = random.pick([.off, .default])
                case 3:
                    player.command("volume")
                    engine.volume = random.pick([1, 0.9, 0.7])
                case 4:
                    player.command("mute")
                    engine.isMuted.toggle()
                default:
                    press(player, songs: songs, random: &random)
                }
                await player.listen(random.below(15_000))
            }
            engine.isMuted = false
            engine.playbackSpeedRate = 1
            await player.settle()
            let step = player.biggestStep()
            if step.step > 0.05 {
                let near = player.commands.filter { abs($0.at - step.at) < 30_000 }.map { "\($0.name)@\($0.at)" }
                let states = player.states.filter { abs($0.at - step.at) < 12_000 }.map { "\($0.name)@\($0.at)" }
                let samples = player.left[max(0, step.at - 4)...min(player.left.count - 1, step.at + 3)].map { String(format: "%.3f", $0) }
                player.problem("a click of \(step.step) at \(step.at) \(samples), near \(near), engine \(states)")
            }
            XCTAssertTrue(player.left.allSatisfy(\.isFinite))
            report(player, "round \(round)")
        }
    }
}

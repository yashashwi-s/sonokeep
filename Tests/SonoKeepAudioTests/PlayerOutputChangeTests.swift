import Foundation
import XCTest
@testable import SonoKeepAudio
@testable import SonoKeepCore

/// What the player does when its output changes under it, when a drive hangs and when a song is overtaken by the next one.
@MainActor
final class PlayerOutputChangeTests: XCTestCase {
    private var folder: URL!

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("SonoKeepOutputs-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: folder)
    }

    private func songs(_ lengths: [Int]) throws -> [CountedSong] {
        try lengths.enumerated().map { try CountedSong(number: $0.offset + 1, frames: $0.element, album: "Album", in: folder) }
    }

    /// An output that no Mac has, under a number of its own.
    private func output(_ uid: String, number: UInt32, isDefault: Bool = false, channels: Int = 2) -> AudioDeviceInfo {
        AudioDeviceInfo(
            deviceID: number, uid: uid, name: uid, manufacturer: "", transportType: .usb, nominalSampleRate: 44_100,
            supportedSampleRates: [44_100], outputChannels: channels, supportsHogMode: false, isDefault: isDefault
        )
    }

    private func eventually(within seconds: Double = 20, _ condition: () -> Bool) async {
        let end = ContinuousClock.now + .seconds(seconds)
        while !condition(), .now < end { try? await Task.sleep(for: .milliseconds(5)) }
    }

    /// Bit-Perfect hands the samples to the output as they are. An output with one speaker then played the left side alone.
    func testAnOutputWithOneSpeakerGetsBothSides() {
        let engine = AudioPlaybackEngine()
        let bitPerfect = PerDeviceAudioSettings(deviceUID: "Test DAC", bitPerfectEnabled: true)
        func direct(_ channels: Int, _ settings: PerDeviceAudioSettings?) -> Bool {
            engine.shouldUseDirectHALOutput(
                device: output("Test DAC", number: 900_001, channels: channels), devSettings: settings
            )
        }
        XCTAssertFalse(direct(1, bitPerfect))
        XCTAssertTrue(direct(2, bitPerfect))
        XCTAssertTrue(direct(8, bitPerfect))
        XCTAssertFalse(direct(2, PerDeviceAudioSettings(deviceUID: "Test DAC", bitPerfectEnabled: false)))
    }

    /// Opens the same song again at its place, as a new output or another rate does.
    private func reopen(_ engine: AudioPlaybackEngine) {
        if engine.activeOutputDevice?.uid != "Test DAC" {
            engine.configureProtectedOutputForTesting(
                device: output("Test DAC", number: 900_001), bitPerfectEnabled: false, isExclusiveModeActive: false, isDoPActive: false
            )
        }
        var settings = PerDeviceAudioSettings(deviceUID: "Test DAC")
        settings.dsdOverPCM = true
        engine.updateDeviceSettings(settings)
    }

    /// Headphones plugged in during an album: the next song was not prepared any more, and there was a gap before it.
    func testTheNextSongStillFollowsWithoutAGapAfterTheOutputWasReopened() async throws {
        let songs = try songs([70_000, 40_000])
        let player = OfflinePlayer(songs: songs, speed: 4)
        defer { player.close() }
        await player.play(songs)
        await player.listen(8_000)
        reopen(player.engine)
        await player.settle()
        await player.listen(90_000)
        let runs = player.runs()
        let next = try XCTUnwrap(runs.firstIndex { $0.song == 2 })
        XCTAssertGreaterThan(next, 0)
        XCTAssertEqual(runs[max(0, next - 1)].lastFrame, 69_999)
        XCTAssertEqual(runs[max(0, next - 1)].end, runs[next].at, "frames of silence between the songs")
        XCTAssertEqual(player.problems, [])
    }

    /// The timer then stopped the music after the present song.
    func testSleepAtTheEndOfTheAlbumOutlivesANewOutput() async throws {
        let songs = try songs([60_000, 60_000])
        let player = OfflinePlayer(songs: songs, speed: 4)
        defer { player.close() }
        await player.play(songs)
        player.engine.setSleepTimerEndOfAlbum()
        await player.listen(8_000)
        reopen(player.engine)
        await player.settle()
        await player.listen(70_000)
        XCTAssertEqual(player.shownSong, "song 2")
        XCTAssertEqual(player.engine.sleepTimer.mode, .endOfAlbum)
        XCTAssertEqual(player.problems, [])
    }

    /// A song on a drive that has gone fails to open only after a while. Another one plays by then and has to go on.
    func testASongThatFailsToOpenTooLateDoesNotStopTheNextOne() async throws {
        let songs = try songs([20_000, 120_000])
        // Opening a pipe waits until somebody writes to it.
        let path = songs[0].track.filePath
        try FileManager.default.removeItem(atPath: path)
        XCTAssertEqual(mkfifo(path, 0o600), 0)
        let player = OfflinePlayer(songs: songs, speed: 1)
        defer { player.close() }
        let first = Task { await player.play([songs[0]]) }
        await eventually { player.engine.status == .loading }
        try await Task.sleep(for: .milliseconds(300))
        guard player.engine.status == .loading else { throw XCTSkip("Opening the pipe did not wait") }
        await player.play([songs[1]])
        XCTAssertEqual(player.engine.status, .playing)
        let pipe = open(path, O_RDWR)
        try FileManager.default.removeItem(atPath: path)
        close(pipe)
        await first.value
        XCTAssertEqual(player.engine.status, .playing)
        XCTAssertEqual(player.shownSong, "song 2")
        XCTAssertEqual(player.problems, [])
    }

    /// A read from a network drive that is gone can hang for minutes. No other song could be played until then.
    func testAReadThatHangsDoesNotHoldUpAnotherSong() async throws {
        let songs = try songs([20_000, 60_000])
        let player = OfflinePlayer(songs: songs, speed: 2)
        defer { player.close() }
        await player.play([songs[0]])
        await player.listen(2_000)
        let isBack = DispatchSemaphore(value: 0)
        defer { isBack.signal() }
        player.engine.readerQueue.async { isBack.wait() }
        let second = Task { await player.play([songs[1]]) }
        await eventually { player.engine.status == .playing && player.shownSong == "song 2" }
        XCTAssertEqual(player.engine.status, .playing)
        XCTAssertEqual(player.shownSong, "song 2")
        guard player.engine.status == .playing else { return }
        await second.value
        await player.checkWhatIsShown()
        XCTAssertEqual(player.problems, [])
    }

    @MainActor private final class Report {
        var song: UUID?
        var seconds = 0.0
    }

    /// The music stopped and nobody was told why, nor where it had been.
    func testASongThatCannotGoOnReportsItsPlace() async throws {
        let songs = try songs([120_000])
        let player = OfflinePlayer(songs: songs, speed: 1)
        defer { player.close() }
        let report = Report()
        player.engine.onRestartFailed = { track, seconds, _ in
            report.song = track.id
            report.seconds = seconds
        }
        await player.play(songs)
        await player.listen(30_000)
        try FileManager.default.removeItem(atPath: songs[0].track.filePath)
        reopen(player.engine)
        await eventually { report.song != nil }
        XCTAssertEqual(player.engine.status, .stopped)
        XCTAssertEqual(report.song, songs[0].track.id)
        XCTAssertGreaterThan(report.seconds, 0.5)
    }

    /// The playing song was put into another folder. With the next change of the output the music stopped.
    func testASongWhoseFileWasMovedGoesOnOnANewOutput() async throws {
        let songs = try songs([120_000])
        let player = OfflinePlayer(songs: songs, speed: 1)
        defer { player.close() }
        let report = Report()
        player.engine.onRestartFailed = { track, _, _ in report.song = track.id }
        await player.play(songs)
        await player.listen(30_000)
        var moved = songs[0].track
        moved.filePath = folder.appendingPathComponent("Moved.wav").path
        try FileManager.default.moveItem(atPath: songs[0].track.filePath, toPath: moved.filePath)
        player.engine.songFileDidMove(moved)
        reopen(player.engine)
        await player.settle()
        await player.listen(20_000)
        XCTAssertNil(report.song)
        XCTAssertEqual(player.engine.status, .playing)
        XCTAssertGreaterThan(player.runs().last?.lastFrame ?? 0, 35_000)
    }

    /// A USB device that resets itself comes back under another number before anyone has looked.
    func testAnOutputThatComesBackUnderAnotherNumberIsNotLeftSilent() async throws {
        let songs = try songs([120_000])
        let player = OfflinePlayer(songs: songs, speed: 1)
        defer { player.close() }
        await player.play(songs)
        await player.listen(6_000)
        player.engine.configureProtectedOutputForTesting(
            device: output("Test DAC", number: 900_001), bitPerfectEnabled: false, isExclusiveModeActive: false, isDoPActive: false
        )
        player.engine.deviceManager.onDevicesChangedInternal?([output("Test DAC", number: 900_002)])
        await eventually { player.engine.status != .playing }
        // Paused, as after unplugging, or stopped on a Mac that has no other output.
        XCTAssertNotEqual(player.engine.status, .playing, "it says that it plays, to a device that is gone")
    }

    /// Pause was pressed while the song was still opening, and then the headphones were pulled out. With "Pause when an output
    /// is unplugged" off, the song started through the speakers.
    func testPausePressedWhileASongOpensOutlivesALostOutput() async throws {
        let songs = try songs([120_000])
        for pauses in [true, false] {
            let player = OfflinePlayer(songs: songs, speed: 1)
            defer { player.close() }
            player.engine.pauseOnOutputDeviceDisconnect = pauses
            player.run { await player.play(songs) }
            await eventually { player.engine.status != .stopped }
            guard player.engine.status == .loading else { throw XCTSkip("The song was open too quickly") }
            player.engine.pause()
            player.engine.handleActiveDeviceLost()
            guard player.engine.status != .stopped else { throw XCTSkip("Needs an audio output") }
            try await Task.sleep(for: .milliseconds(600))
            XCTAssertEqual(player.engine.status, .paused, "Pause when unplugged: \(pauses)")
            XCTAssertTrue(player.left.allSatisfy { $0 == 0 }, "Pause when unplugged: \(pauses)")
            player.engine.resume()
            await eventually { player.engine.status == .playing }
            XCTAssertEqual(player.engine.status, .playing)
            XCTAssertEqual(player.shownSong, "song 1")
        }
    }

    /// Paused for hours, the player still woke the Mac 67 times a second to look at a buffer nobody takes music from.
    func testAPausedPlayerLetsTheMacRest() async throws {
        let songs = try songs([120_000, 120_000])
        let player = OfflinePlayer(songs: songs, speed: 4)
        defer { player.close() }
        await player.play(songs)
        await player.listen(8_000)
        XCTAssertTrue(player.engine.isRenderEventTimerRunning)
        player.command("pause")
        player.engine.pause()
        await eventually { !player.engine.isRenderEventTimerRunning }
        XCTAssertFalse(player.engine.isRenderEventTimerRunning)
        // The rest grows in half a second.
        try await Task.sleep(for: .milliseconds(1_000))
        let before = player.engine.readerRestsForTesting
        XCTAssertGreaterThan(before, 0, "the buffer is not full")
        try await Task.sleep(for: .milliseconds(1_500))
        XCTAssertLessThan(player.engine.readerRestsForTesting - before, 20)
        player.command("resume")
        player.engine.resume()
        await player.listen(260_000)
        player.checkEverySample()
        XCTAssertEqual(player.problems, [])
    }

    func testTheRestOfTheReaderIsShortWhileMusicMoves() {
        var rest = AudioPlaybackEngine.ReaderRest()
        XCTAssertEqual((1...4).map { rest.next(heardUpTo: $0 * 512) }, [15, 15, 15, 15])
        XCTAssertEqual((1...7).map { _ in rest.next(heardUpTo: 4 * 512) }, [30, 60, 120, 240, 240, 240, 240])
        XCTAssertEqual(rest.next(heardUpTo: 5 * 512), 15)
        XCTAssertEqual(rest.next(heardUpTo: 5 * 512), 30)
    }

    /// Headphones pulled out pause the music. The clock for the song's events then ran on, 50 times a second for hours.
    func testALostOutputLeavesNoClockRunning() async throws {
        let songs = try songs([120_000])
        let player = OfflinePlayer(songs: songs, speed: 1)
        defer { player.close() }
        player.engine.pauseOnOutputDeviceDisconnect = true
        await player.play(songs)
        await player.listen(4_000)
        player.engine.handleActiveDeviceLost()
        XCTAssertNotEqual(player.engine.status, .playing)
        XCTAssertFalse(player.engine.isRenderEventTimerRunning)
        guard player.engine.status == .paused else { throw XCTSkip("Needs an audio output") }
        player.engine.resume()
        await eventually { player.engine.status == .playing }
        XCTAssertTrue(player.engine.isRenderEventTimerRunning)
    }

    /// Pulled out while they played, headphones left their own correction and crossfeed on the speakers.
    func testTheSettingsOfTheHeadphonesDoNotStayOnTheNextOutput() {
        let engine = AudioPlaybackEngine()
        let correction = HeadphoneProfile(id: "own-correction", name: "Mine", manufacturer: "", preampDb: -3, bands: [])
        engine.registerHeadphoneProfile(correction)
        engine.configureProtectedOutputForTesting(
            device: output("Test Headphones", number: 900_003), bitPerfectEnabled: false, isExclusiveModeActive: false, isDoPActive: false
        )
        engine.updateDeviceSettings(PerDeviceAudioSettings(
            deviceUID: "Test Headphones", preferredHeadphoneProfileID: correction.id, crossfeedOverride: .default
        ))
        XCTAssertEqual(engine.equalizer.headphoneProfile?.id, correction.id)
        XCTAssertEqual(engine.crossfeedPreset, .default)
        engine.handleActiveDeviceLost()
        XCTAssertNil(engine.equalizer.headphoneProfile)
        XCTAssertEqual(engine.crossfeedPreset, .off)
    }

    /// The menu shows the Mac's default output as chosen then, but the music stayed on the old one.
    func testTheDefaultIsFollowedWhileTheChosenOutputIsAway() async throws {
        let engine = AudioPlaybackEngine()
        guard let real = engine.deviceManager.defaultOutputDevice() else { throw XCTSkip("Needs an audio output") }
        try engine.selectOutputDevice(uid: real.uid)
        engine.configureProtectedOutputForTesting(
            device: output("Speakers", number: 900_001), bitPerfectEnabled: false, isExclusiveModeActive: false, isDoPActive: false
        )
        XCTAssertNil(engine.chosenOutputDeviceUID)
        engine.deviceManager.onDefaultDeviceChanged?(output("AirPods", number: 900_002, isDefault: true))
        await eventually { engine.activeOutputDevice?.uid == "AirPods" }
        XCTAssertEqual(engine.activeOutputDevice?.uid, "AirPods")
        // The one picked in SonoKeep stays when it is there.
        try engine.selectOutputDevice(uid: real.uid)
        engine.deviceManager.onDefaultDeviceChanged?(output("AirPods", number: 900_002, isDefault: true))
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertEqual(engine.activeOutputDevice?.uid, real.uid)
    }

    /// The clock is up to a quarter of a second behind. On a new output that much was heard again after Pause.
    func testPauseKnowsWhereTheMusicIs() async throws {
        let songs = try songs([120_000])
        let player = OfflinePlayer(songs: songs, speed: 1)
        defer { player.close() }
        await player.play(songs)
        await player.listen(27_000)
        let heard = try XCTUnwrap(player.place(of: player.left.count - 1))
        player.engine.pause()
        XCTAssertEqual(player.engine.currentTimeSeconds * 44_100, Double(heard.frame), accuracy: 1_100)
    }

    /// The next song is buffered already. Leaving it out means opening the paused one again, and a bit of it was heard.
    func testStopAfterThisSongInPauseMakesNoSound() async throws {
        let songs = try songs([70_000, 60_000])
        let player = OfflinePlayer(songs: songs, speed: 2)
        defer { player.close() }
        await player.play(songs)
        await player.listen(20_000)
        player.engine.pause()
        await player.listen(10_000)
        XCTAssertEqual(player.engine.status, .paused)
        let paused = player.left.count
        // The app starts nothing after a song that was to be the last.
        player.engine.onTrackFinished = nil
        player.engine.stopAfterCurrent = true
        try await Task.sleep(for: .milliseconds(700))
        await player.settle()
        await player.listen(10_000)
        XCTAssertEqual(player.engine.status, .paused)
        XCTAssertTrue(player.right[paused...].allSatisfy { $0 == 0 }, "sound while paused")
        player.engine.resume()
        await player.listen(80_000)
        XCTAssertFalse(player.runs().contains { $0.song == 2 }, "the next song was heard")
        XCTAssertEqual(player.runs().last?.lastFrame, 69_999)
    }

    func testRepeatOneStaysWithoutAGapAfterAJumpNearTheEnd() async throws {
        let songs = try songs([80_000])
        let player = OfflinePlayer(songs: songs, speed: 2)
        defer { player.close() }
        player.queue.repeatMode = .one
        await player.play(songs)
        // By now the repeat is buffered.
        await player.listen(50_000)
        try await player.engine.seek(to: 1)
        await player.listen(60_000)
        let runs = player.runs()
        let end = try XCTUnwrap(runs.firstIndex { $0.lastFrame == 79_999 })
        XCTAssertGreaterThan(runs.count, end + 1)
        XCTAssertEqual(runs[min(end + 1, runs.count - 1)].at, runs[end].end, "frames of silence before the repeat")
        XCTAssertEqual(player.problems, [])
    }

    /// The first song of the next album is mixed in seconds before the end of this one.
    func testSleepAtTheEndOfTheAlbumLeavesTheNextAlbumOut() async throws {
        let songs = [
            try CountedSong(number: 1, frames: 90_000, album: "One", in: folder),
            try CountedSong(number: 2, frames: 90_000, album: "Two", in: folder)
        ]
        let player = OfflinePlayer(songs: songs, speed: 1)
        defer { player.close() }
        player.engine.crossfadeSeconds = 1
        await player.play(songs)
        await player.listen(30_000)
        // The app starts nothing after the sleep timer.
        player.engine.onTrackFinished = nil
        player.engine.setSleepTimerEndOfAlbum()
        let chosen = player.left.count
        await player.listen(90_000)
        // Song 1 lies below 0.0313 on the right side. Anything above it is the other one.
        XCTAssertFalse(player.right[chosen...].contains { $0 > 0.032 }, "the next album was heard")
        XCTAssertEqual(player.runs().filter { $0.song == 1 }.last?.lastFrame, 89_999)
        XCTAssertTrue(player.engine.didStopForSleepTimer)
    }

    /// The first disc is not the whole album. The timer stopped the music there.
    func testSleepAtTheEndOfTheAlbumPlaysTheSecondDiscToo() async throws {
        let songs = [
            try CountedSong(number: 1, frames: 60_000, album: "One (Disc 1)", in: folder),
            try CountedSong(number: 2, frames: 60_000, album: "One (Disc 2)", in: folder),
            try CountedSong(number: 3, frames: 60_000, album: "Two (Disc 1)", in: folder)
        ]
        let player = OfflinePlayer(songs: songs)
        defer { player.close() }
        var ended: [String] = []
        await player.play(songs)
        player.engine.setSleepTimerEndOfAlbum()
        let goesOn = player.engine.onTrackFinished
        player.engine.onTrackFinished = { track in
            ended.append(track.album)
            if ended.count < 2 { goesOn?(track) } // The app starts nothing after the sleep timer.
        }
        await player.listen(250_000)
        XCTAssertEqual(ended, ["One (Disc 1)", "One (Disc 2)"])
        XCTAssertTrue(player.engine.didStopForSleepTimer)
        XCTAssertEqual(player.runs().map(\.song), [1, 2])
    }

    /// The timer can run out between two songs, while the next one is being chosen. It must not start then.
    func testASleepTimerThatRunsOutBetweenTwoSongsIsRemembered() async throws {
        let engine = AudioPlaybackEngine()
        XCTAssertEqual(engine.status, .stopped)
        engine.startSleepTimer(minutes: 0.05, fadeOutSeconds: 5)
        await eventually(within: 10) { engine.sleepTimer.mode == .off }
        XCTAssertEqual(engine.sleepTimer.mode, .off)
        XCTAssertTrue(engine.didStopForSleepTimer)
    }
}

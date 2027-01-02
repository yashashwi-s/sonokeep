import AVFoundation
import XCTest
@testable import SonoKeepAudio
import SonoKeepCore
@testable import SonoKeep

/// The moments between two songs: the sleep timer, missing files, and changes of the queue in the last seconds.
final class MobilePlaybackEdgeTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("SonoKeepEdges-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: folder)
        try super.tearDownWithError()
    }

    // MARK: - Helpers

    /// A steady tone at half loudness.
    private func writeSong(_ title: String, album: String = "Album", seconds: Double = 40) throws -> Track {
        let url = folder.appendingPathComponent("\(title).wav")
        let rate = 48_000
        let period: [Int16] = (0..<48).map { index in
            Int16((sin(Double(index) / 48.0 * 2.0 * Double.pi) * 16_000.0).rounded())
        }
        var samples = Data()
        for value in period { withUnsafeBytes(of: value.littleEndian) { samples.append(contentsOf: $0) } }
        var sound = Data()
        for _ in 0..<Int(seconds * 1_000) { sound.append(samples) }
        var file = Data()
        func text(_ value: String) { file.append(contentsOf: Array(value.utf8)) }
        func number<T: FixedWidthInteger>(_ value: T) {
            withUnsafeBytes(of: value.littleEndian) { file.append(contentsOf: $0) }
        }
        text("RIFF"); number(UInt32(36 + sound.count)); text("WAVE")
        text("fmt "); number(UInt32(16)); number(UInt16(1)); number(UInt16(1))
        number(UInt32(rate)); number(UInt32(rate * 2)); number(UInt16(2)); number(UInt16(16))
        text("data"); number(UInt32(sound.count))
        file.append(sound)
        try file.write(to: url)
        return Track(filePath: url.path, format: .wav, sampleRate: rate, bitDepth: 16, channels: 1,
                     durationSeconds: seconds, isLossless: true, title: title, artists: ["Artist"], album: album)
    }

    private func missingSong(_ title: String) -> Track {
        Track(filePath: folder.appendingPathComponent("\(title).wav").path, format: .wav, sampleRate: 48_000,
              durationSeconds: 40, title: title, artists: ["Artist"], album: "Album")
    }

    @MainActor
    private func makePlayer(database: LibraryDatabase? = nil) throws -> MobilePlaybackController {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "audio.sonokeep.tests.edges.\(UUID().uuidString)"))
        return MobilePlaybackController(
            database: try database ?? LibraryDatabase(inMemory: true), engine: MobileAudioEngine(enableAudioSession: false),
            musicDirectoryURL: folder, userDefaults: defaults, enableSystemIntegration: false
        )
    }

    @MainActor
    private func eventually(_ condition: () -> Bool) async -> Bool {
        for _ in 0..<1_500 {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return condition()
    }

    /// Takes the sound out of the buffer as the speaker would. Only for a player that is paused.
    @MainActor
    private func hearToTheEnd(_ engine: MobileAudioEngine) async throws -> Bool {
        let ring = try XCTUnwrap(engine.renderContext).ringBuffer
        var left = [Float](repeating: 0, count: 4_096)
        var right = left
        return await eventually {
            while ring.read(left: &left, right: &right, frameCount: 4_096) > 0 {}
            engine.signalDecodeWake()
            return engine.hasPlayedToEnd
        }
    }

    private func loudest(_ samples: [Float]) -> Float {
        samples.map { abs($0) }.max() ?? 0
    }

    // MARK: - An empty queue

    @MainActor
    func testTheFirstSongAddedToAnEmptyQueueWaitsInThePlayer() async throws {
        let one = try writeSong("One"), two = try writeSong("Two")
        for addsLast in [true, false] {
            let player = try makePlayer()
            if addsLast { player.enqueueLast([one, two]) } else { player.enqueueNext([one, two]) }
            XCTAssertEqual(player.currentTrack?.id, one.id, "The player shows it")
            XCTAssertFalse(player.isPlaying, "Adding does not start the music")
            player.togglePlayPause()
            let plays = await eventually { player.isPlaying && player.engine.status == .playing }
            XCTAssertTrue(plays)
            XCTAssertEqual(player.engine.currentTrack?.id, one.id)
            player.stopPlayback()
        }
        let player = try makePlayer()
        player.enqueueLast([one])
        player.undoLastQueueMutation()
        XCTAssertNil(player.currentTrack)
        XCTAssertTrue(player.queue.isEmpty)
    }

    // MARK: - Missing files

    @MainActor
    func testARepeatingQueueGoesOnWhenItsLastSongIsMissing() async throws {
        let player = try makePlayer()
        defer { player.stopPlayback() }
        let one = try writeSong("One")
        await player.play(tracks: [one, missingSong("Gone")], startingAt: 0)
        player.repeatMode = .all
        await player.handleStreamCompleted()
        XCTAssertEqual(player.currentQueueIndex, 0)
        XCTAssertEqual(player.currentTrack?.id, one.id)
        XCTAssertTrue(player.isPlaying)
        XCTAssertNil(player.lastPlaybackError)
    }

    @MainActor
    func testASongThatWasMissingForAWhileKeepsItsPlace() async throws {
        let player = try makePlayer()
        defer { player.stopPlayback() }
        let one = try writeSong("One")
        let away = folder.appendingPathComponent("away")
        try FileManager.default.moveItem(atPath: one.filePath, toPath: away.path)
        await player.play(tracks: [one], startingAt: 0, sourceLabel: nil, elapsedSeconds: 7, startPaused: true)
        XCTAssertEqual(player.playbackStatus, .stopped)
        XCTAssertNotNil(player.lastPlaybackError)

        try FileManager.default.moveItem(atPath: away.path, toPath: one.filePath)
        player.resumePlayback()
        let isBack = await eventually { player.engine.status == .playing && player.isPlaying }
        XCTAssertTrue(isBack)
        XCTAssertGreaterThanOrEqual(player.currentTime, 6.9)
    }

    @MainActor
    func testPauseWithoutASongLeavesNothingToGoOnWith() {
        let engine = MobileAudioEngine(enableAudioSession: false)
        engine.pause()
        XCTAssertEqual(engine.status, .stopped)
    }

    @MainActor
    func testASongThatBreaksOffKeepsItsPlaceAndAFinishedOneDoesNot() async throws {
        for breaksOff in [true, false] {
            let database = try LibraryDatabase(inMemory: true)
            let player = try makePlayer(database: database)
            defer { player.stopPlayback() }
            let one = try writeSong("One", seconds: 60)
            try await database.upsertTracks([one])
            await player.play(tracks: [one], startingAt: 0, sourceLabel: nil, elapsedSeconds: 30, startPaused: true)
            try await database.updateResumePosition(trackID: one.id, seconds: 20)
            let context = try XCTUnwrap(player.engine.renderContext)
            context.readFailedFlag.store(breaksOff, ordering: .releasing)
            await player.handleStreamCompleted()
            await player.waitForPendingQueueWrites()
            let stored = try await database.fetchTrack(id: one.id)
            let place = try XCTUnwrap(stored).resumePositionSeconds
            if breaksOff {
                XCTAssertEqual(try XCTUnwrap(place), 30, accuracy: 1)
            } else {
                XCTAssertNil(place)
            }
        }
    }

    // MARK: - The sleep timer

    @MainActor
    func testPlayAfterTheSleepTimerGoesOnWithTheNextSong() async throws {
        let player = try makePlayer()
        defer { player.stopPlayback() }
        let one = try writeSong("One", seconds: 1), two = try writeSong("Two")
        // Set first: a song this short is decoded, together with the next one, within a moment.
        player.setSleepTimerEndOfSong()
        await player.play(tracks: [one, two], startingAt: 0, sourceLabel: nil, elapsedSeconds: 0, startPaused: true)
        let isHeard = try await hearToTheEnd(player.engine)
        XCTAssertTrue(isHeard)
        await player.handleStreamCompleted()
        XCTAssertEqual(player.sleepTimerMode, .off)
        XCTAssertEqual(player.currentTrack?.id, one.id)
        XCTAssertFalse(player.isPlaying)

        player.resumePlayback()
        let goesOn = await eventually { player.currentTrack?.id == two.id && player.engine.status == .playing }
        XCTAssertTrue(goesOn)
        XCTAssertEqual(player.currentQueueIndex, 1)
    }

    @MainActor
    func testPlayAfterTheSleepTimerStartsTheLastSongAgain() async throws {
        let player = try makePlayer()
        defer { player.stopPlayback() }
        let one = try writeSong("One", seconds: 1)
        player.setSleepTimerEndOfSong()
        await player.play(tracks: [one], startingAt: 0, sourceLabel: nil, elapsedSeconds: 0, startPaused: true)
        let isHeard = try await hearToTheEnd(player.engine)
        XCTAssertTrue(isHeard)
        await player.handleStreamCompleted()

        // One press is enough, and the song is opened anew for it.
        let before = player.engine.decoderStream
        player.resumePlayback()
        let isOpenedAgain = await eventually {
            player.engine.decoderStream != nil && player.engine.decoderStream !== before
        }
        XCTAssertTrue(isOpenedAgain)
        XCTAssertEqual(player.currentTrack?.id, one.id)
    }

    /// The music had stopped after a song, and then another app made a sound without ever saying that it was over. The first
    /// press of Play only loaded the next song.
    @MainActor
    func testPlayAfterTheLastWantedSongIsNotHeldUpByAnotherApp() async throws {
        for isTimer in [true, false] {
            let player = try makePlayer()
            defer { player.stopPlayback() }
            let one = try writeSong("One", seconds: 1), two = try writeSong("Two")
            if isTimer { player.setSleepTimerEndOfSong() } else { player.stopAfterCurrentTrack = true }
            await player.play(tracks: [one, two], startingAt: 0, sourceLabel: nil, elapsedSeconds: 0, startPaused: true)
            let isHeard = try await hearToTheEnd(player.engine)
            XCTAssertTrue(isHeard)
            await player.handleStreamCompleted()
            XCTAssertEqual(player.currentTrack?.id, one.id)

            player.engine.handleInterruptionNotification(
                typeRaw: AVAudioSession.InterruptionType.began.rawValue, optionsRaw: nil
            )
            player.resumePlayback()
            let isLoaded = await eventually { player.engine.currentTrack?.id == two.id && player.engine.status != .loading }
            XCTAssertTrue(isLoaded)
            XCTAssertTrue(player.isPlaying, "One press of Play is enough")
            XCTAssertEqual(player.playbackStatus, .playing)
            XCTAssertFalse(player.engine.isInterrupted)
        }
    }

    /// The fade can reach its end in the same moment as the clock of the timer. Its report then waits until the
    /// next Play, and must not stop the music again.
    @MainActor
    func testAnOldReportOfTheFadeDoesNotStopTheMusicAgain() async throws {
        let engine = MobileAudioEngine(enableAudioSession: false)
        defer { engine.stop() }
        try await engine.play(track: try writeSong("One"), startPaused: true)
        let context = try XCTUnwrap(engine.renderContext)
        let isReady = await eventually { context.ringBuffer.availableToRead >= 40_000 }
        XCTAssertTrue(isReady)
        var reports = 0
        engine.onSleepFadeFinished = { reports += 1 }

        context.isPlayingFlag.store(true, ordering: .releasing)
        engine.beginSleepFadeOut(durationSeconds: 0.2)
        var left = [Float](repeating: 0, count: 2_048)
        var right = left
        for _ in 0..<8 { _ = context.render(left: &left, right: &right, frameCount: 2_048) }
        XCTAssertFalse(context.isPlayingFlag.load(ordering: .acquiring), "The fade has reached its end")

        engine.pause()
        engine.resume()
        XCTAssertEqual(engine.status, .playing)
        let isRead = await eventually { context.eventQueue.peek() == nil }
        XCTAssertTrue(isRead)
        XCTAssertEqual(engine.status, .playing)
        XCTAssertEqual(reports, 0)
    }

    /// The last moment of the fade must stay as quiet as it was.
    @MainActor
    func testTheMusicStaysQuietWhenTheSleepTimerStopsIt() async throws {
        let player = try makePlayer()
        defer { player.stopPlayback() }
        let one = try writeSong("One")
        await player.play(tracks: [one], startingAt: 0, sourceLabel: nil, elapsedSeconds: 0, startPaused: true)
        let engine = player.engine
        let context = try XCTUnwrap(engine.renderContext)
        let isReady = await eventually { context.ringBuffer.availableToRead >= 70_000 }
        XCTAssertTrue(isReady)

        context.isPlayingFlag.store(true, ordering: .releasing)
        var left = [Float](repeating: 0, count: 2_400)
        var right = left
        for _ in 0..<4 { _ = context.render(left: &left, right: &right, frameCount: 2_400) }
        let loud = loudest(left)
        XCTAssertGreaterThan(loud, 0.05)

        engine.beginSleepFadeOut(durationSeconds: 1)
        for _ in 0..<19 { _ = context.render(left: &left, right: &right, frameCount: 2_400) }
        engine.onSleepFadeFinished?()
        _ = context.render(left: &left, right: &right, frameCount: 480)
        XCTAssertLessThan(loudest(Array(left.prefix(480))), loud * 0.2)
        XCTAssertFalse(player.isPlaying)
    }

    /// After a jump to another album its songs follow each other again without a gap and without a fade.
    @MainActor
    func testTheTimerForTheEndOfTheAlbumFollowsToTheNextAlbum() async throws {
        let player = try makePlayer()
        defer { player.stopPlayback() }
        let last = try writeSong("Last", album: "First Album")
        let next = try writeSong("Next", album: "Second Album", seconds: 1)
        let after = try writeSong("After", album: "Second Album")
        await player.play(tracks: [last, next, after], startingAt: 0)
        player.setSleepTimerEndOfAlbum()
        player.pausePlayback()
        await player.play(tracks: [last, next, after], startingAt: 1, sourceLabel: nil, elapsedSeconds: 0, startPaused: true)
        XCTAssertEqual(player.sleepTimerMode, .endOfAlbum)
        let follows = await eventually { player.engine.decoderStream?.currentTrack.id == after.id }
        XCTAssertTrue(follows, "The decoder goes on to the next song while this one is still to be heard")
    }

    // MARK: - The last seconds of a song, when the next one is already decoded

    @MainActor
    func testASongPutInFrontOfTheDecodedOneFollowsAfterIt() async throws {
        let player = try makePlayer()
        defer { player.stopPlayback() }
        let one = try writeSong("One"), two = try writeSong("Two"), three = try writeSong("Three")
        let extra = try writeSong("Extra")
        await player.play(tracks: [one, two, three], startingAt: 0)
        player.enqueueNext([extra])
        XCTAssertEqual(player.queue.map(\.id), [one.id, extra.id, two.id, three.id])
        player.engine.onGaplessTrackAdvanced?(two, player.engine.currentFormatSnapshot)
        let isShown = await eventually { player.currentTrack?.id == two.id }
        XCTAssertTrue(isShown)
        XCTAssertEqual(player.currentQueueIndex, 1)
        XCTAssertEqual(player.queue.map(\.id), [one.id, two.id, extra.id, three.id])
    }

    @MainActor
    func testStoppingAfterThisSongInItsLastSecondsWaitsAtTheNextOne() async throws {
        let one = try writeSong("One"), two = try writeSong("Two")
        for usesSleepTimer in [true, false] {
            let player = try makePlayer()
            await player.play(tracks: [one, two], startingAt: 0)
            if usesSleepTimer { player.setSleepTimerEndOfSong() } else { player.stopAfterCurrentTrack = true }
            player.engine.onGaplessTrackAdvanced?(two, player.engine.currentFormatSnapshot)
            let isShown = await eventually { player.currentTrack?.id == two.id }
            XCTAssertTrue(isShown, "What Play will go on with is shown")
            XCTAssertFalse(player.isPlaying)
            XCTAssertEqual(player.playbackStatus, .paused)
            XCTAssertEqual(player.sleepTimerMode, .off)
            XCTAssertFalse(player.stopAfterCurrentTrack)
            player.stopPlayback()
        }
    }
}

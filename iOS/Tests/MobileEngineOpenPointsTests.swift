import AVFoundation
import XCTest
@testable import SonoKeepAudio
import SonoKeepCore
@testable import SonoKeep

/// What happens to presses, jumps and changes of the sound output while the next song is still being opened.
final class MobileEngineOpenPointsTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("SonoKeepOpenPoints-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: folder)
        try super.tearDownWithError()
    }

    // MARK: - Helpers

    /// Silence that a decoder accepts, long enough not to end during a test.
    private func writeSong(_ title: String, rate: Int = 48_000, seconds: Int = 40) throws -> Track {
        let url = folder.appendingPathComponent("\(title).wav")
        let byteCount = rate * 2 * seconds
        var file = Data()
        func text(_ value: String) { file.append(contentsOf: Array(value.utf8)) }
        func number<T: FixedWidthInteger>(_ value: T) {
            withUnsafeBytes(of: value.littleEndian) { file.append(contentsOf: $0) }
        }
        text("RIFF"); number(UInt32(36 + byteCount)); text("WAVE")
        text("fmt "); number(UInt32(16)); number(UInt16(1)); number(UInt16(1))
        number(UInt32(rate)); number(UInt32(rate * 2)); number(UInt16(2)); number(UInt16(16))
        text("data"); number(UInt32(byteCount))
        file.append(Data(count: byteCount))
        try file.write(to: url)
        return Track(filePath: url.path, format: .wav, sampleRate: rate, bitDepth: 16, channels: 1,
                     durationSeconds: Double(seconds), isLossless: true, title: title, artists: ["Artist"], album: "Album")
    }

    /// The engine asks for access to a file before it opens it, so a test can see every opening and hold it up.
    private final class Gate: @unchecked Sendable {
        private let lock = NSLock()
        private var held: [String: DispatchSemaphore] = [:]
        private var askedPaths: [String] = []
        private var openedPaths: [String] = []

        func hold(_ track: Track) { lock.withLock { held[track.filePath] = DispatchSemaphore(value: 0) } }
        func letGo(_ track: Track) { _ = lock.withLock { held.removeValue(forKey: track.filePath) }?.signal() }

        /// Files somebody wanted to play. This part runs on the main thread.
        var asked: [String] { lock.withLock { askedPaths } }
        /// Files that were really opened, away from the main thread.
        var opened: [String] { lock.withLock { openedPaths } }

        func access(_ path: String) {
            if Thread.isMainThread {
                lock.withLock { askedPaths.append(path) }
                return
            }
            let semaphore: DispatchSemaphore? = lock.withLock {
                openedPaths.append(path)
                return held[path]
            }
            _ = semaphore?.wait(timeout: .now() + 60)
        }
    }

    @MainActor
    private func makeEngine(_ gate: Gate) -> MobileAudioEngine {
        let engine = MobileAudioEngine(enableAudioSession: false)
        engine.securityScopedAccessResolver = { path in
            gate.access(path)
            return nil
        }
        return engine
    }

    @MainActor
    private func eventually(_ condition: () -> Bool) async -> Bool {
        for _ in 0..<1_500 {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return condition()
    }

    // MARK: - Presses and jumps while a song is opened

    @MainActor
    func testTheLastPressCountsWhileTheNextSongOpens() async throws {
        let one = try writeSong("One"), two = try writeSong("Two"), three = try writeSong("Three")
        let gate = Gate()
        let engine = makeEngine(gate)
        defer { engine.stop() }
        try await engine.play(track: one)
        XCTAssertEqual(engine.status, .playing)

        gate.hold(two)
        let second = Task { @MainActor in try await engine.play(track: two) }
        let isOpeningTwo = await eventually { gate.opened.contains(two.filePath) }
        XCTAssertTrue(isOpeningTwo)
        engine.pause()
        engine.resume()
        XCTAssertNotEqual(engine.status, .playing, "The song before must not sound again")
        engine.pause()
        gate.letGo(two)
        try await second.value
        XCTAssertEqual(engine.currentTrack?.id, two.id)
        XCTAssertEqual(engine.status, .paused, "Pause was pressed last")

        gate.hold(three)
        let third = Task { @MainActor in try await engine.play(track: three, startPaused: true) }
        let isOpeningThree = await eventually { gate.opened.contains(three.filePath) }
        XCTAssertTrue(isOpeningThree)
        engine.pause()
        engine.resume()
        gate.letGo(three)
        try await third.value
        XCTAssertEqual(engine.currentTrack?.id, three.id)
        XCTAssertEqual(engine.status, .playing, "Play was pressed last")
    }

    @MainActor
    func testJumpingWhileTheNextSongOpensStaysWithThatSong() async throws {
        let one = try writeSong("One"), two = try writeSong("Two")
        let gate = Gate()
        let engine = makeEngine(gate)
        defer { engine.stop() }
        try await engine.play(track: one)

        gate.hold(two)
        let second = Task { @MainActor in try await engine.play(track: two) }
        let isOpening = await eventually { gate.opened.contains(two.filePath) }
        XCTAssertTrue(isOpening)
        engine.seek(to: 5)
        engine.setPlaybackRate(1.25)
        gate.letGo(two)
        try await second.value
        XCTAssertEqual(engine.currentTrack?.id, two.id)
        XCTAssertEqual(engine.status, .playing)
        XCTAssertGreaterThanOrEqual(engine.currentPlaybackTimeSeconds, 4.9)
        let isDecoding = await eventually { (engine.renderContext?.currentPlaybackSeconds() ?? 0) >= 4.9 }
        XCTAssertTrue(isDecoding, "The song goes on from the chosen place")
    }

    // MARK: - Many quick skips

    @MainActor
    func testOnlyTheLastOfManySkipsIsOpened() async throws {
        let songs = try ["One", "Two", "Three", "Four"].map { try writeSong($0) }
        let gate = Gate()
        let engine = makeEngine(gate)
        defer { engine.stop() }
        gate.hold(songs[0])
        var presses = [Task { @MainActor in try await engine.play(track: songs[0]) }]
        let isOpening = await eventually { gate.opened.contains(songs[0].filePath) }
        XCTAssertTrue(isOpening)
        for song in songs.dropFirst() {
            presses.append(Task { @MainActor in try await engine.play(track: song) })
            let isWanted = await eventually { gate.asked.contains(song.filePath) }
            XCTAssertTrue(isWanted)
        }
        gate.letGo(songs[0])
        for press in presses { try await press.value }
        XCTAssertEqual(gate.opened, [songs[0].filePath, songs[3].filePath], "The songs in between are not opened")
        XCTAssertEqual(engine.currentTrack?.id, songs[3].id)
        XCTAssertEqual(engine.status, .playing)
        XCTAssertEqual(engine.decoderStream?.currentTrack.id, songs[3].id)
    }

    /// The next song is opened while this one plays. Jumping in this one must not leave a gap before the next.
    @MainActor
    func testJumpingKeepsTheNextSongThatIsBeingOpened() async throws {
        let one = try writeSong("One"), two = try writeSong("Two"), three = try writeSong("Three")
        let gate = Gate()
        let engine = makeEngine(gate)
        defer { engine.stop() }
        gate.hold(two)
        try await engine.play(track: one, nextTrack: two)
        let isOpening = await eventually { gate.opened.contains(two.filePath) }
        XCTAssertTrue(isOpening)
        engine.seek(to: 3)
        gate.letGo(two)
        let isReady = await eventually { engine.decoderStream?.preloadedNextTrack?.id == two.id }
        XCTAssertTrue(isReady)

        // The queue changes while a song is opened to follow: that song must not follow any more.
        gate.hold(three)
        engine.preloadNextTrack(three)
        let isOpeningThree = await eventually { gate.opened.contains(three.filePath) }
        XCTAssertTrue(isOpeningThree)
        engine.preloadNextTrack(two)
        gate.letGo(three)
        let isTwoOpenedAgain = await eventually { gate.opened.filter { $0 == two.filePath }.count == 2 }
        XCTAssertTrue(isTwoOpenedAgain)
        let isTwoNext = await eventually { engine.decoderStream?.preloadedNextTrack?.id == two.id }
        XCTAssertTrue(isTwoNext)
    }

    /// Starting near the end of a song primes all remaining frames before `preloadNextTrack` finishes.
    /// The decode loop must stay alive and splice the next song gaplessly once it opens.
    @MainActor
    func testNextSongStillFollowsWhenPlayStartsNearTrackEnd() async throws {
        let one = try writeSong("One", seconds: 20), two = try writeSong("Two")
        let gate = Gate()
        let engine = makeEngine(gate)
        defer { engine.stop() }
        gate.hold(two)
        try await engine.play(track: one, nextTrack: two, startAtSeconds: 19.96, startPaused: true)
        let isOpening = await eventually { gate.opened.contains(two.filePath) }
        XCTAssertTrue(isOpening)
        XCTAssertEqual(engine.renderContext?.decoderFinishedFlag.load(ordering: .acquiring), false)
        gate.letGo(two)
        let promoted = await eventually { engine.decoderStream?.currentTrack.id == two.id }
        XCTAssertTrue(promoted, "Next song must splice gaplessly instead of ending on primed EOF")
        XCTAssertEqual(engine.renderContext?.decoderFinishedFlag.load(ordering: .acquiring), false)
    }

    /// The listener names the next song just after the last moment of this one was read. It follows, and the song does not
    /// count as read to its end before.
    @MainActor
    func testASongNamedAfterTheLastMomentWasReadStillFollows() async throws {
        let one = try writeSong("One", seconds: 20), two = try writeSong("Two")
        for isJump in [false, true] {
            let gate = Gate()
            let engine = makeEngine(gate)
            defer { engine.stop() }
            gate.hold(two)
            var landed = false
            let opening: Task<Void, any Error>?
            if isJump {
                try await engine.play(track: one, startPaused: true)
                opening = nil
                engine.onProgressUpdated = { seconds, _ in if seconds > 19.9 { landed = true } }
                engine.seek(to: 19.98)
            } else {
                gate.hold(one)
                opening = Task { @MainActor in
                    try await engine.play(track: one, startAtSeconds: 19.98, startPaused: true)
                    landed = true
                }
                let isOpening = await eventually { gate.opened.contains(one.filePath) }
                XCTAssertTrue(isOpening)
                gate.letGo(one)
            }
            // The main thread is held up here, so that the song is named before the player goes on with what was read.
            let context = try XCTUnwrap(engine.renderContext)
            let limit = Date().addingTimeInterval(30)
            while !context.decoderFinishedFlag.load(ordering: .acquiring), Date() < limit { Thread.sleep(forTimeInterval: 0.002) }
            XCTAssertTrue(context.decoderFinishedFlag.load(ordering: .acquiring))
            XCTAssertFalse(landed)
            engine.preloadNextTrack(two)
            try await opening?.value
            let isThere = await eventually { landed }
            XCTAssertTrue(isThere)
            let isNextOpening = await eventually { gate.opened.contains(two.filePath) }
            XCTAssertTrue(isNextOpening)
            XCTAssertFalse(context.decoderFinishedFlag.load(ordering: .acquiring), isJump ? "after a jump" : "after a start")
            gate.letGo(two)
            let follows = await eventually { engine.decoderStream?.currentTrack.id == two.id }
            XCTAssertTrue(follows)
            XCTAssertFalse(context.decoderFinishedFlag.load(ordering: .acquiring))
        }
    }

    /// Seeking into the last few milliseconds while the next song is still opening must not mark EOF and abandon it.
    @MainActor
    func testNextSongStillFollowsWhenSeekingNearEndWhilePreloadOpens() async throws {
        let one = try writeSong("One", seconds: 20), two = try writeSong("Two")
        let gate = Gate()
        let engine = makeEngine(gate)
        defer { engine.stop() }
        gate.hold(two)
        try await engine.play(track: one, nextTrack: two, startPaused: true)
        let isOpening = await eventually { gate.opened.contains(two.filePath) }
        XCTAssertTrue(isOpening)
        var landed = false
        engine.onProgressUpdated = { seconds, _ in if seconds > 19.9 { landed = true } }
        engine.seek(to: 19.98)
        let isThere = await eventually { landed }
        XCTAssertTrue(isThere)
        XCTAssertEqual(engine.renderContext?.decoderFinishedFlag.load(ordering: .acquiring), false)
        gate.letGo(two)
        let promoted = await eventually { engine.decoderStream?.currentTrack.id == two.id }
        XCTAssertTrue(promoted, "Next song must splice gaplessly after seeking near EOF while opening")
        XCTAssertEqual(engine.renderContext?.decoderFinishedFlag.load(ordering: .acquiring), false)
    }

    /// Paused with less than 0.2 s left while the next song is still opening: the decode loop must wait for the preload.
    @MainActor
    func testNextSongStillFollowsWhenPausedWithShortBufferRemainingWhilePreloadOpens() async throws {
        let one = try writeSong("One", seconds: 20), two = try writeSong("Two")
        let gate = Gate()
        let engine = makeEngine(gate)
        defer { engine.stop() }
        gate.hold(two)
        try await engine.play(track: one, nextTrack: two, startPaused: true)
        let isOpening = await eventually { gate.opened.contains(two.filePath) }
        XCTAssertTrue(isOpening)
        var landed = false
        engine.onProgressUpdated = { seconds, _ in if seconds > 19.8 { landed = true } }
        engine.seek(to: 19.85)
        let isThere = await eventually { landed }
        XCTAssertTrue(isThere)
        try await Task.sleep(for: .milliseconds(80))
        XCTAssertEqual(engine.renderContext?.decoderFinishedFlag.load(ordering: .acquiring), false)
        gate.letGo(two)
        let promoted = await eventually { engine.decoderStream?.currentTrack.id == two.id }
        XCTAssertTrue(promoted, "Decode loop must stay alive while paused with an in-flight preload")
    }

    /// At another speed the last 70 ms are still in the time-scaler. They must be in the buffer before the sound runs out,
    /// also when the next song takes long to open.
    @MainActor
    func testTheEndOfASongAtAnotherSpeedDoesNotComeTooLate() async throws {
        let one = try writeSong("One", seconds: 20), two = try writeSong("Two")
        let gate = Gate()
        let engine = makeEngine(gate)
        defer { engine.stop() }
        gate.hold(two)
        defer { gate.letGo(two) }
        engine.setPlaybackRate(1.25, preservePitch: true)
        try await engine.play(track: one, nextTrack: two, startAtSeconds: 19, startPaused: true)
        let isOpening = await eventually { gate.opened.contains(two.filePath) }
        XCTAssertTrue(isOpening)
        let context = try XCTUnwrap(engine.renderContext)
        context.isPlayingFlag.store(true, ordering: .releasing)
        var left = [Float](repeating: 0, count: 1_024)
        var right = left
        let isComplete = await eventually {
            if context.decoderFinishedFlag.load(ordering: .acquiring) { return true }
            while context.ringBuffer.availableToRead > 7_200 {
                _ = context.render(left: &left, right: &right, frameCount: 1_024)
            }
            engine.signalDecodeWake()
            return false
        }
        XCTAssertTrue(isComplete, "The rest is added while more than 0.1 s are left, not when nearly nothing is")
        XCTAssertGreaterThan(context.ringBuffer.availableToRead, 4_800)
    }

    /// Changing the next song while a new primary track is opening must not open it on the dying previous stream.
    @MainActor
    func testPreloadChangedWhileOpeningNewSongDoesNotOpenOnOldStream() async throws {
        let one = try writeSong("One"), two = try writeSong("Two"), three = try writeSong("Three"), four = try writeSong("Four")
        let gate = Gate()
        let engine = makeEngine(gate)
        defer { engine.stop() }
        try await engine.play(track: one, startPaused: true)
        gate.hold(two)
        let opening = Task { @MainActor in try await engine.play(track: two, nextTrack: three, startPaused: true) }
        let isOpeningTwo = await eventually { gate.opened.contains(two.filePath) }
        XCTAssertTrue(isOpeningTwo)
        engine.preloadNextTrack(four)
        gate.letGo(two)
        try await opening.value
        let isReady = await eventually { engine.decoderStream?.preloadedNextTrack?.id == four.id }
        XCTAssertTrue(isReady)
        XCTAssertEqual(gate.opened.filter { $0 == four.filePath }.count, 1)
        XCTAssertFalse(gate.opened.contains(three.filePath))
    }

    /// An overtaken preload that fails to open must not clear a next song that is already preloaded.
    @MainActor
    func testOvertakenFailingPreloadDoesNotWipeAlreadyPreloadedSong() async throws {
        let one = try writeSong("One"), two = try writeSong("Two"), missing = try writeSong("Missing")
        let gate = Gate()
        let engine = makeEngine(gate)
        defer { engine.stop() }
        try await engine.play(track: one, nextTrack: two, startPaused: true)
        let isTwoReady = await eventually { engine.decoderStream?.preloadedNextTrack?.id == two.id }
        XCTAssertTrue(isTwoReady)
        try FileManager.default.removeItem(atPath: missing.filePath)
        gate.hold(missing)
        engine.preloadNextTrack(missing)
        let isOpeningMissing = await eventually { gate.opened.contains(missing.filePath) }
        XCTAssertTrue(isOpeningMissing)
        gate.hold(two)
        engine.preloadNextTrack(two)
        gate.letGo(missing)
        let isTwoReopening = await eventually { gate.opened.filter { $0 == two.filePath }.count == 2 }
        XCTAssertTrue(isTwoReopening)
        XCTAssertEqual(engine.decoderStream?.preloadedNextTrack?.id, two.id, "Overtaken failing preload must not clear the stream")
        gate.letGo(two)
    }

    /// Disarming a practice loop must restore the preloaded next song without needing a separate queue change.
    @MainActor
    func testDisarmingPracticeLoopPreloadsNextSongAgain() async throws {
        let one = try writeSong("One"), two = try writeSong("Two")
        let engine = makeEngine(Gate())
        defer { engine.stop() }
        try await engine.play(track: one, nextTrack: two, startPaused: true)
        let isReady = await eventually { engine.decoderStream?.preloadedNextTrack?.id == two.id }
        XCTAssertTrue(isReady)
        let loop = TrackPracticeLoop(trackID: one.id, trackPath: one.filePath, name: "Solo", startSeconds: 2, endSeconds: 6)
        try await engine.arm(loop: loop, plan: nil)
        XCTAssertNil(engine.decoderStream?.preloadedNextTrack)
        await engine.disarm()
        let isReadyAgain = await eventually { engine.decoderStream?.preloadedNextTrack?.id == two.id }
        XCTAssertTrue(isReadyAgain)
    }

    /// The file of the next song is moved in the moment it is being opened. It is asked for again at its new place.
    @MainActor
    func testANextSongThatIsMovedWhileItOpensStillFollows() async throws {
        let one = try writeSong("One"), two = try writeSong("Two")
        let newPath = folder.appendingPathComponent("Two moved.wav").path
        let gate = Gate()
        let engine = makeEngine(gate)
        defer { engine.stop() }
        gate.hold(two)
        try await engine.play(track: one, nextTrack: two)
        let isOpening = await eventually { gate.opened.contains(two.filePath) }
        XCTAssertTrue(isOpening)
        try FileManager.default.moveItem(atPath: two.filePath, toPath: newPath)
        engine.songFileDidMove(from: two.filePath, to: newPath)
        gate.letGo(two)
        let isReady = await eventually { engine.decoderStream?.preloadedNextTrack?.filePath == newPath }
        XCTAssertTrue(isReady)
        XCTAssertEqual(gate.opened, [one.filePath, two.filePath, newPath], "It is asked for once more, not again and again")
    }

    /// Skipping 15 seconds ahead shortly before the end lands on the last moment, where the next song already begins.
    @MainActor
    func testJumpingToTheLastMomentShowsTheNextSong() async throws {
        let one = try writeSong("One", seconds: 20), two = try writeSong("Two")
        let engine = makeEngine(Gate())
        defer { engine.stop() }
        try await engine.play(track: one, nextTrack: two, startPaused: true)
        let isReady = await eventually { engine.decoderStream?.preloadedNextTrack?.id == two.id }
        XCTAssertTrue(isReady)
        var followed: [UUID] = []
        var hasLanded = false
        engine.onGaplessTrackAdvanced = { track, _ in followed.append(track.id) }
        engine.onProgressUpdated = { seconds, _ in if seconds > 19.9 { hasLanded = true } }
        engine.seek(to: 19.98)
        let isThere = await eventually { hasLanded }
        XCTAssertTrue(isThere)
        XCTAssertEqual(engine.currentTrack?.id, one.id, "Nothing of the next song was heard yet")

        // The player stays paused, so this test is the only one that takes sound out of the buffer.
        engine.renderContext?.isPlayingFlag.store(true, ordering: .releasing)
        var left = [Float](repeating: 0, count: 2_048)
        var right = left
        engine.renderWaveMTestingBlock(left: &left, right: &right, frameCount: 2_048)
        XCTAssertEqual(followed, [two.id])
        XCTAssertEqual(engine.currentTrack?.id, two.id)
    }

    // MARK: - The output changes its sample rate

    /// A DAC plugged in while nothing plays: the next song must not run at half speed.
    @MainActor
    func testANewOutputRateWhileNothingPlaysIsUsedByTheNextSong() async throws {
        let one = try writeSong("One"), fine = try writeSong("Fine", rate: 96_000, seconds: 20)
        let engine = makeEngine(Gate())
        defer { engine.stop() }
        try await engine.play(track: one, startPaused: true)
        XCTAssertEqual(engine.renderContext?.outputSampleRate, 48_000)
        engine.stop()
        engine.reconfigureForHardwareSampleRateChange(newSampleRate: 96_000)
        try await engine.play(track: fine, startPaused: true)
        XCTAssertEqual(engine.configuredSampleRateHz, 96_000)
        XCTAssertEqual(engine.renderContext?.outputSampleRate, 96_000)
    }

    /// A DAC often switches its rate in the moment the next song is opened. The song before must not come back.
    @MainActor
    func testANewOutputRateWhileTheNextSongOpensDoesNotBringBackTheSongBefore() async throws {
        let one = try writeSong("One"), two = try writeSong("Two")
        let gate = Gate()
        let engine = makeEngine(gate)
        defer { engine.stop() }
        try await engine.play(track: one)
        gate.hold(two)
        let second = Task { @MainActor in try await engine.play(track: two) }
        let isOpening = await eventually { gate.opened.contains(two.filePath) }
        XCTAssertTrue(isOpening)
        engine.reconfigureForHardwareSampleRateChange(newSampleRate: 96_000)
        gate.letGo(two)
        try await second.value
        // Once for the old rate and once for the new one.
        let isOpenedAgain = await eventually { gate.opened.filter { $0 == two.filePath }.count == 2 }
        XCTAssertTrue(isOpenedAgain)
        let isPlaying = await eventually { engine.status == .playing }
        XCTAssertTrue(isPlaying)
        XCTAssertEqual(engine.currentTrack?.id, two.id)
        XCTAssertEqual(gate.opened.filter { $0 == one.filePath }.count, 1)
    }

    /// The decoder is up to three seconds ahead. A new rate in the last seconds of a song must not skip the next one.
    @MainActor
    func testANewOutputRateNearTheEndOfASongDoesNotSkipTheNextOne() async throws {
        let one = try writeSong("One", seconds: 1), two = try writeSong("Two")
        let gate = Gate()
        let engine = makeEngine(gate)
        defer { engine.stop() }
        try await engine.play(track: one, nextTrack: two, startPaused: true)
        let isDecodingTwo = await eventually { engine.decoderStream?.currentTrack.id == two.id }
        XCTAssertTrue(isDecodingTwo)
        XCTAssertEqual(engine.currentTrack?.id, one.id, "The first song is still the one that is heard")
        engine.reconfigureForHardwareSampleRateChange(newSampleRate: 96_000)
        let isOneOpenedAgain = await eventually { gate.opened.filter { $0 == one.filePath }.count == 2 }
        XCTAssertTrue(isOneOpenedAgain)
        let isTwoNext = await eventually { gate.opened.filter { $0 == two.filePath }.count == 2 }
        XCTAssertTrue(isTwoNext)
        XCTAssertEqual(engine.currentTrack?.id, one.id)
        XCTAssertEqual(engine.status, .paused)
    }

    // MARK: - Other things that happen while a song is opened

    @MainActor
    func testALoopSwitchedOffWhileTheSongIsOpenedAgainStaysOff() async throws {
        let one = try writeSong("One")
        let gate = Gate()
        let engine = makeEngine(gate)
        defer { engine.stop() }
        try await engine.play(track: one, startPaused: true)
        let loop = TrackPracticeLoop(trackID: one.id, trackPath: one.filePath, name: "Solo", startSeconds: 2, endSeconds: 6)
        try await engine.arm(loop: loop, plan: nil)
        XCTAssertEqual(engine.decoderStream?.isLoopActive, true)
        gate.hold(one)
        let again = Task { @MainActor in try await engine.play(track: one, startPaused: true) }
        let isOpening = await eventually { gate.opened.count == 2 }
        XCTAssertTrue(isOpening)
        await engine.disarm()
        gate.letGo(one)
        try await again.value
        XCTAssertEqual(engine.decoderStream?.isLoopActive, false)
    }

    /// iOS can start its sound system anew at any moment. The song being opened goes on, not the one before.
    @MainActor
    func testARestartOfTheSoundSystemWhileTheNextSongOpensStaysWithThatSong() async throws {
        let one = try writeSong("One"), two = try writeSong("Two")
        let gate = Gate()
        let engine = makeEngine(gate)
        defer { engine.stop() }
        try await engine.play(track: one)
        gate.hold(two)
        let second = Task { @MainActor in try await engine.play(track: two) }
        let isOpening = await eventually { gate.opened.contains(two.filePath) }
        XCTAssertTrue(isOpening)
        var isBack = false
        engine.onMediaServicesReset = { isBack = true }
        engine.handleMediaServicesReset()
        gate.letGo(two)
        try await second.value
        let isDone = await eventually { isBack }
        XCTAssertTrue(isDone)
        XCTAssertEqual(engine.currentTrack?.id, two.id)
        XCTAssertEqual(engine.status, .playing)
        XCTAssertEqual(gate.opened.filter { $0 == one.filePath }.count, 1)
    }

    /// Seeking back when the decoder has already entered the next song schedules a reopen Task.
    /// A queue change and a headphone unplug (or call) arriving before that Task runs must not be overwritten.
    @MainActor
    func testReopenOnSeekBackKeepsQueueChangeAndPauseThatArrivedBeforeItRan() async throws {
        let one = try writeSong("One", seconds: 1), two = try writeSong("Two"), three = try writeSong("Three")
        let gate = Gate()
        let engine = makeEngine(gate)
        defer { engine.stop() }
        try await engine.play(track: one, nextTrack: two, startPaused: true)
        let isDecodingTwo = await eventually { engine.decoderStream?.currentTrack.id == two.id }
        XCTAssertTrue(isDecodingTwo)
        engine.resume()
        XCTAssertEqual(engine.status, .playing)

        // Schedule reopen() on MainActor, then mutate queue & unplug headphones synchronously before it executes.
        engine.seek(to: 0.2)
        engine.preloadNextTrack(three)
        engine.handleRouteChangeNotification(reasonRaw: AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue)

        let reopenedWithThree = await eventually {
            gate.opened.filter { $0 == one.filePath }.count == 2
                && (engine.decoderStream?.preloadedNextTrack?.id == three.id
                    || engine.decoderStream?.currentTrack.id == three.id)
        }
        XCTAssertTrue(reopenedWithThree, "Pending reopen must keep the latest next song")
        XCTAssertEqual(engine.currentTrack?.id, one.id)
        XCTAssertEqual(engine.status, .paused, "Pending reopen must stay paused after headphone unplug")
    }

    /// A hardware sample-rate change schedules a reopen Task. A newer next song and a call arriving before it runs must hold.
    @MainActor
    func testSampleRateChangeKeepsNextSongAndInterruptionThatArrivedBeforeItRan() async throws {
        let one = try writeSong("One"), two = try writeSong("Two"), three = try writeSong("Three")
        let gate = Gate()
        let engine = makeEngine(gate)
        defer { engine.stop() }
        try await engine.play(track: one, nextTrack: two)
        let isTwoReady = await eventually { engine.decoderStream?.preloadedNextTrack?.id == two.id }
        XCTAssertTrue(isTwoReady)

        engine.reconfigureForHardwareSampleRateChange(newSampleRate: 96_000)
        engine.preloadNextTrack(three)
        engine.handleInterruptionNotification(
            typeRaw: AVAudioSession.InterruptionType.began.rawValue,
            optionsRaw: nil
        )

        let reopenedAtNewRate = await eventually {
            gate.opened.filter { $0 == one.filePath }.count == 2
                && engine.decoderStream?.preloadedNextTrack?.id == three.id
        }
        XCTAssertTrue(reopenedAtNewRate, "Sample-rate reopen must keep the latest next song")
        XCTAssertEqual(engine.currentTrack?.id, one.id)
        XCTAssertEqual(engine.status, .paused, "Sample-rate reopen must stay silent during a call")
        XCTAssertTrue(engine.isInterrupted, "Sample-rate reopen must not clear an active interruption")
    }

    /// Stopping playback right after mediaServicesWereReset must not resurrect playback when the reset Task executes.
    /// The old sound output reports its end right after iOS has started the sound system anew. The music stayed off.
    @MainActor
    func testAWaitingReportOfTheOldOutputDoesNotSilenceTheMusicAfterARestartOfTheSoundSystem() async throws {
        let one = try writeSong("One")
        let engine = makeEngine(Gate())
        defer { engine.stop() }
        try await engine.play(track: one)
        XCTAssertEqual(engine.status, .playing)
        engine.handleMediaServicesReset()
        XCTAssertNil(engine.renderContext)
        engine.handleEngineConfigurationChange()
        let isOpenedAgain = await eventually { engine.renderContext != nil && engine.status != .loading }
        XCTAssertTrue(isOpenedAgain)
        XCTAssertEqual(engine.currentTrack?.id, one.id)
        XCTAssertEqual(engine.status, .playing)
    }

    @MainActor
    func testMediaServicesResetStaysStoppedIfStopArrivedBeforeItRan() async throws {
        let one = try writeSong("One")
        let engine = makeEngine(Gate())
        defer { engine.stop() }
        try await engine.play(track: one)
        var didNotify = false
        engine.onMediaServicesReset = { didNotify = true }

        engine.handleMediaServicesReset()
        engine.stop()

        let notified = await eventually { didNotify }
        XCTAssertTrue(notified)
        XCTAssertEqual(engine.status, .stopped)
        XCTAssertNil(engine.currentTrack)
    }

    // MARK: - The saved room response

    @MainActor
    private func makePlayer(_ defaults: UserDefaults) throws -> MobilePlaybackController {
        MobilePlaybackController(
            database: try LibraryDatabase(inMemory: true), engine: MobileAudioEngine(enableAudioSession: false),
            musicDirectoryURL: folder, userDefaults: defaults, enableSystemIntegration: false
        )
    }

    /// Saves a room response the way the listener does, and gives the settings a new start of the app begins with.
    @MainActor
    private func defaultsWithRoomResponse() async throws -> (defaults: UserDefaults, copy: URL) {
        let suite = "audio.sonokeep.tests.openpoints.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let room = try writeSong("Room \(UUID().uuidString)", seconds: 1)
        let player = try makePlayer(defaults)
        try await player.loadImpulseResponse(from: URL(fileURLWithPath: room.filePath))
        let path = try XCTUnwrap(player.convolutionSettings.impulseFilePath)
        return (defaults, try XCTUnwrap(MobilePlaybackController.resolveImpulseURL(for: path)))
    }

    @MainActor
    func testTheSavedRoomResponseIsReadyBeforeTheFirstSong() async throws {
        let saved = try await defaultsWithRoomResponse()
        defer { try? FileManager.default.removeItem(at: saved.copy) }
        let song = try writeSong("One")
        let player = try makePlayer(saved.defaults)
        defer { player.stopPlayback() }
        XCTAssertNil(player.loadedImpulseInfo, "The start of the app does not wait for it")
        XCTAssertNotNil(player.storedImpulseTask)
        player.storedImpulseWaitLimit = .seconds(60)
        await player.play(tracks: [song], startingAt: 0)
        XCTAssertTrue(player.isPlaying)
        XCTAssertEqual(player.loadedImpulseInfo?.frameCount, 48_000)
        XCTAssertNotNil(player.engine.convolutionEngine.currentLoadedInfo)
        XCTAssertNil(player.storedImpulseTask)
    }

    /// The first song began without the room correction and jumped back by its delay when that set in.
    @MainActor
    func testASongBeginsWithTheRoomCorrection() async throws {
        let engine = MobileAudioEngine(enableAudioSession: false)
        defer { engine.stop() }
        var response = [Float](repeating: 0, count: 32_768)
        response[16_384] = 1
        engine.convolutionEngine.updateSettings(
            ConvolutionSettings(isEnabled: true, impulseFilePath: "memory://impulse.wav", autoNormalizeGain: false)
        )
        _ = try engine.convolutionEngine.loadRawImpulse(left: response, sampleRate: engine.configuredSampleRateHz)
        try await engine.play(track: try writeSong("One"), startPaused: true)
        XCTAssertTrue(engine.convolutionEngine.isAudioThreadActive)
        var left = [Float](repeating: 0.5, count: 512)
        var right = left
        engine.convolutionEngine.processStereo(left: &left, right: &right, frameCount: 512)
        XCTAssertEqual(left.map(abs).max() ?? 1, 0, accuracy: 1e-4, "The plain sound must not be heard first")
    }

    /// A room response that takes long to read must not keep the music silent.
    @MainActor
    func testTheFirstSongDoesNotWaitForeverForTheRoomResponse() async throws {
        let saved = try await defaultsWithRoomResponse()
        defer { try? FileManager.default.removeItem(at: saved.copy) }
        let song = try writeSong("One")
        let player = try makePlayer(saved.defaults)
        defer { player.stopPlayback() }
        let reading = try XCTUnwrap(player.storedImpulseTask)
        player.storedImpulseWaitLimit = .zero
        await player.play(tracks: [song], startingAt: 0)
        XCTAssertTrue(player.isPlaying)
        await reading.value
        XCTAssertEqual(player.loadedImpulseInfo?.frameCount, 48_000)
        XCTAssertTrue(player.engine.convolutionEngine.isAudioThreadActive)
        XCTAssertTrue(player.isPlaying)
    }

    @MainActor
    func testADamagedRoomResponseDoesNotStopTheMusic() async throws {
        let saved = try await defaultsWithRoomResponse()
        defer { try? FileManager.default.removeItem(at: saved.copy) }
        try Data("not music".utf8).write(to: saved.copy)
        let song = try writeSong("One")
        let player = try makePlayer(saved.defaults)
        defer { player.stopPlayback() }
        await player.play(tracks: [song], startingAt: 0)
        XCTAssertTrue(player.isPlaying)
        XCTAssertNil(player.loadedImpulseInfo)
        XCTAssertFalse(player.engine.convolutionEngine.isAudioThreadActive)
    }

    @MainActor
    func testARoomResponseRemovedWhileItIsReadStaysRemoved() async throws {
        let saved = try await defaultsWithRoomResponse()
        defer { try? FileManager.default.removeItem(at: saved.copy) }
        let player = try makePlayer(saved.defaults)
        let reading = try XCTUnwrap(player.storedImpulseTask)
        player.clearImpulseResponse()
        await reading.value
        XCTAssertNil(player.loadedImpulseInfo)
        XCTAssertNil(player.convolutionSettings.impulseFilePath)
        XCTAssertNil(player.engine.convolutionEngine.currentLoadedInfo)
        XCTAssertFalse(player.engine.convolutionEngine.isAudioThreadActive)
    }

    // MARK: - Interruptions in the middle of a song change

    @MainActor
    private func makePlayerWithSession(
        gate: Gate? = nil
    ) throws -> (player: MobilePlaybackController, defaults: UserDefaults, sessionURL: URL, suite: String) {
        let suite = "audio.sonokeep.tests.openpoints.int.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let sessionURL = folder.appendingPathComponent("session-\(UUID().uuidString).json")
        let engine = MobileAudioEngine(enableAudioSession: false)
        if let gate {
            engine.securityScopedAccessResolver = { path in
                gate.access(path)
                return nil
            }
        }
        let player = MobilePlaybackController(
            database: try LibraryDatabase(inMemory: true),
            engine: engine,
            musicDirectoryURL: folder,
            userDefaults: defaults,
            enableSystemIntegration: false,
            placeDefaults: defaults,
            sessionStorageURL: sessionURL
        )
        return (player, defaults, sessionURL, suite)
    }

    /// A call arrives at the exact seam when one song ends and the controller is about to start the next.
    /// Song 2 must load paused at 0:00 during the call, and resume from 0:00 when the call ends with `.shouldResume`.
    @MainActor
    func testCallAtSongChangeSeamPausesNextSongAndResumesAfterCall() async throws {
        let one = try writeSong("One"), two = try writeSong("Two")
        let setup = try makePlayerWithSession()
        defer {
            setup.player.stopPlayback()
            UserDefaults(suiteName: setup.suite)?.removePersistentDomain(forName: setup.suite)
        }
        let player = setup.player
        await player.play(tracks: [one, two], startingAt: 0)
        XCTAssertTrue(player.isPlaying)

        // Force the seam: stream completion schedules handleStreamCompleted, and a call begins before it runs.
        player.engine.stop()
        player.engine.onStreamCompleted?()
        player.engine.handleInterruptionNotification(
            typeRaw: AVAudioSession.InterruptionType.began.rawValue,
            optionsRaw: nil
        )

        let advancedToTwo = await eventually { player.currentTrack?.id == two.id && player.engine.currentTrack?.id == two.id }
        XCTAssertTrue(advancedToTwo, "Queue must advance to song 2")
        XCTAssertFalse(player.isPlaying, "Song 2 must stay silent during the call")
        XCTAssertEqual(player.playbackStatus, .paused)
        XCTAssertTrue(player.engine.isInterrupted)
        XCTAssertEqual(player.currentTime, 0.0, accuracy: 0.1)

        // Call ends with .shouldResume -> song 2 resumes from 0:00.
        player.engine.handleInterruptionNotification(
            typeRaw: AVAudioSession.InterruptionType.ended.rawValue,
            optionsRaw: AVAudioSession.InterruptionOptions.shouldResume.rawValue
        )
        XCTAssertTrue(player.isPlaying, "Song 2 must resume after the call ends with .shouldResume")
        XCTAssertEqual(player.currentTrack?.id, two.id)
        XCTAssertEqual(player.currentQueueIndex, 1)
    }

    /// Another app takes audio at the song-change seam (no `.shouldResume`). Song 2 stays paused at 0:00.
    @MainActor
    func testOtherAppAtSongChangeSeamKeepsNextSongSilent() async throws {
        let one = try writeSong("One"), two = try writeSong("Two")
        let setup = try makePlayerWithSession()
        defer {
            setup.player.stopPlayback()
            UserDefaults(suiteName: setup.suite)?.removePersistentDomain(forName: setup.suite)
        }
        let player = setup.player
        await player.play(tracks: [one, two], startingAt: 0)
        XCTAssertTrue(player.isPlaying)

        player.engine.stop()
        player.engine.onStreamCompleted?()
        player.engine.handleInterruptionNotification(
            typeRaw: AVAudioSession.InterruptionType.began.rawValue,
            optionsRaw: nil
        )

        let advancedToTwo = await eventually { player.currentTrack?.id == two.id && player.engine.currentTrack?.id == two.id }
        XCTAssertTrue(advancedToTwo)
        XCTAssertFalse(player.isPlaying)

        // Other app finishes without .shouldResume -> stays paused at 0:00.
        player.engine.handleInterruptionNotification(
            typeRaw: AVAudioSession.InterruptionType.ended.rawValue,
            optionsRaw: 0
        )
        XCTAssertFalse(player.isPlaying, "Another app ending without .shouldResume must leave song 2 paused")
        XCTAssertEqual(player.currentTrack?.id, two.id)
        XCTAssertEqual(player.currentTime, 0.0, accuracy: 0.1)
    }

    /// Pulled-out headphones at the song-change seam (or during a call at the seam) must keep song 2 paused on speaker.
    @MainActor
    func testHeadphonesUnpluggedAtSongChangeSeamAndDuringCallKeepsNextSongPaused() async throws {
        let one = try writeSong("One"), two = try writeSong("Two")
        let setup = try makePlayerWithSession()
        defer {
            setup.player.stopPlayback()
            UserDefaults(suiteName: setup.suite)?.removePersistentDomain(forName: setup.suite)
        }
        let player = setup.player
        player.engine.applyDetectedRoute(kind: .wiredHeadphones, name: "Wired Headphones", forceNotify: false)
        await player.play(tracks: [one, two], startingAt: 0)
        XCTAssertTrue(player.isPlaying)

        // 1. Headphones pulled out right at the seam.
        player.engine.stop()
        player.engine.onStreamCompleted?()
        player.engine.handleRouteChangeNotification(reasonRaw: AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue)

        let advancedToTwo = await eventually { player.currentTrack?.id == two.id && player.engine.currentTrack?.id == two.id }
        XCTAssertTrue(advancedToTwo)
        XCTAssertFalse(player.isPlaying, "Song 2 must stay paused after headphones are pulled out at the seam")
        XCTAssertEqual(player.currentTime, 0.0, accuracy: 0.1)

        // 2. Call arrives at the seam, headphones are pulled out during the call (route becomes speaker), call ends.
        player.engine.applyDetectedRoute(kind: .wiredHeadphones, name: "Wired Headphones", forceNotify: false)
        await player.play(tracks: [one, two], startingAt: 0)
        player.engine.stop()
        player.engine.onStreamCompleted?()
        player.engine.handleInterruptionNotification(
            typeRaw: AVAudioSession.InterruptionType.began.rawValue,
            optionsRaw: nil
        )
        let advancedDuringCall = await eventually { player.currentTrack?.id == two.id && player.engine.currentTrack?.id == two.id }
        XCTAssertTrue(advancedDuringCall)
        player.engine.applyDetectedRoute(kind: .speaker, name: "iPhone Speaker", forceNotify: false)
        player.engine.handleRouteChangeNotification(reasonRaw: AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue)
        player.engine.handleInterruptionNotification(
            typeRaw: AVAudioSession.InterruptionType.ended.rawValue,
            optionsRaw: AVAudioSession.InterruptionOptions.shouldResume.rawValue
        )
        XCTAssertFalse(player.isPlaying, "Must not resume onto speaker after headphones left during the call")
        XCTAssertEqual(player.currentTrack?.id, two.id)
    }

    /// A call that begins and ends while the next song is still opening notifies resumption and starts playing.
    @MainActor
    func testCallEndingWhileNextSongIsStillOpeningNotifiesAndResumes() async throws {
        let one = try writeSong("One"), two = try writeSong("Two")
        let gate = Gate()
        let engine = makeEngine(gate)
        defer { engine.stop() }
        var interruptionStates: [Bool] = []
        engine.onInterruptionStateChanged = { interruptionStates.append($0) }

        try await engine.play(track: one)
        gate.hold(two)
        let openingTwo = Task { @MainActor in try await engine.play(track: two) }
        let isOpening = await eventually { gate.opened.contains(two.filePath) }
        XCTAssertTrue(isOpening)

        engine.handleInterruptionNotification(
            typeRaw: AVAudioSession.InterruptionType.began.rawValue,
            optionsRaw: nil
        )
        engine.handleInterruptionNotification(
            typeRaw: AVAudioSession.InterruptionType.ended.rawValue,
            optionsRaw: AVAudioSession.InterruptionOptions.shouldResume.rawValue
        )
        gate.letGo(two)
        try await openingTwo.value

        XCTAssertEqual(engine.currentTrack?.id, two.id)
        XCTAssertEqual(engine.status, .playing)
        XCTAssertEqual(interruptionStates, [true, false], "Interruption end while opening must notify listeners")
    }

    /// In the background, headphones pulled out right as a gapless transition crosses into song 2 keeps song 2 paused and saved.
    @MainActor
    func testBackgroundGaplessAdvanceInterruptedByHeadphoneUnplugSavesNewSongPaused() async throws {
        let one = try writeSong("One", seconds: 20), two = try writeSong("Two")
        let setup = try makePlayerWithSession()
        defer {
            setup.player.stopPlayback()
            UserDefaults(suiteName: setup.suite)?.removePersistentDomain(forName: setup.suite)
        }
        let player = setup.player
        await player.play(tracks: [one, two], startingAt: 0, sourceLabel: nil, elapsedSeconds: 0, startPaused: true)
        let isReady = await eventually { player.engine.decoderStream?.preloadedNextTrack?.id == two.id }
        XCTAssertTrue(isReady)

        player.handleEnterBackground()
        XCTAssertTrue(player.isAppInBackground)
        XCTAssertTrue(player.engine.isBackgroundPlaybackMode)

        var landed = false
        let prevProgress = player.engine.onProgressUpdated
        player.engine.onProgressUpdated = { seconds, total in
            prevProgress?(seconds, total)
            if seconds > 19.9 { landed = true }
        }
        player.seek(to: 19.98)
        let isThere = await eventually { landed }
        XCTAssertTrue(isThere)
        let context = try XCTUnwrap(player.engine.renderContext)
        let isReadAhead = await eventually {
            player.engine.decoderStream?.currentTrack.id == two.id && context.ringBuffer.availableToRead > 20_000
        }
        XCTAssertTrue(isReadAhead)

        player.engine.applyDetectedRoute(kind: .wiredHeadphones, name: "Wired Headphones", forceNotify: false)
        player.resumePlayback()
        XCTAssertTrue(player.isPlaying)
        XCTAssertEqual(player.engine.status, .playing)

        // The main thread is held up until song 2 is heard, so nobody has looked at it when the headphones are pulled out.
        // A Simulator without a sound output asks for no sound, so it is taken out here.
        var left = [Float](repeating: 0, count: 2_048)
        var right = left
        let limit = Date().addingTimeInterval(30)
        while context.eventQueue.peek()?.kind != .segmentAdvanced, Date() < limit {
            if player.engine.isAudioEngineRunningForTesting {
                Thread.sleep(forTimeInterval: 0.002)
            } else {
                _ = context.render(left: &left, right: &right, frameCount: 2_048)
            }
        }
        XCTAssertEqual(context.eventQueue.peek()?.kind, .segmentAdvanced)
        XCTAssertEqual(player.engine.currentTrack?.id, one.id)
        XCTAssertEqual(player.currentQueueIndex, 0)
        player.engine.handleRouteChangeNotification(reasonRaw: AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue)
        XCTAssertEqual(player.engine.currentTrack?.id, two.id)
        XCTAssertEqual(player.engine.status, .paused)

        let updatedToTwo = await eventually { player.currentTrack?.id == two.id && player.currentQueueIndex == 1 }
        XCTAssertTrue(updatedToTwo)
        XCTAssertFalse(player.isPlaying)
        XCTAssertEqual(player.playbackStatus, .paused)

        await player.waitForSavedSession()
        let saved = MobilePlaybackController.loadImplicitSessionSnapshot(
            fileURL: setup.sessionURL,
            defaultsData: setup.defaults.data(forKey: "audio.sonokeep.mobile.implicitSession.v1")
        )
        XCTAssertEqual(saved?.currentQueueIndex, 1, "Saved session after background gapless advance + unplug must point to song 2")
        XCTAssertEqual(saved?.queueTrackIDs, [one.id, two.id])
    }
}

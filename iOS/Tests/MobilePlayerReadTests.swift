import XCTest
@testable import SonoKeepAudio
import SonoKeepCore
import SonoKeepIntegrations
@testable import SonoKeep

/// Found by reading the whole player as one piece: what one part leaves behind for the next.
@MainActor
final class MobilePlayerReadTests: XCTestCase {
    private var folder: URL!
    private var database: LibraryDatabase!

    override func setUp() async throws {
        try await super.setUp()
        folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("SonoKeepPlayerRead-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        database = try LibraryDatabase(inMemory: true)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: folder)
        try await super.tearDown()
    }

    private func makePlayer() throws -> MobilePlaybackController {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "audio.sonokeep.tests.playerread.\(UUID().uuidString)"))
        return MobilePlaybackController(
            database: database, engine: MobileAudioEngine(enableAudioSession: false),
            musicDirectoryURL: folder, userDefaults: defaults, enableSystemIntegration: false
        )
    }

    private func song(_ title: String) -> Track {
        Track(filePath: folder.appendingPathComponent("\(title).wav").path, format: .wav, sampleRate: 8_000,
              bitDepth: 32, channels: 1, durationSeconds: 60, title: title, artists: ["Artist"], album: "Album")
    }

    /// A minute of silence for each title, known to the library.
    private func writeSongs(_ titles: String...) async throws -> [Track] {
        let size = 60 * 32_000
        var file = Data()
        func text(_ value: String) { file.append(contentsOf: Array(value.utf8)) }
        func number<T: FixedWidthInteger>(_ value: T) {
            withUnsafeBytes(of: value.littleEndian) { file.append(contentsOf: $0) }
        }
        text("RIFF"); number(UInt32(36 + size)); text("WAVE")
        text("fmt "); number(UInt32(16)); number(UInt16(3)); number(UInt16(1))
        number(UInt32(8_000)); number(UInt32(32_000)); number(UInt16(4)); number(UInt16(32))
        text("data"); number(UInt32(size))
        file.append(Data(count: size))
        let songs = titles.map { song($0) }
        for song in songs { try file.write(to: URL(fileURLWithPath: song.filePath)) }
        try await database.upsertTracks(songs)
        return songs
    }

    private func titles(_ player: MobilePlaybackController) -> [String] { player.queue.map(\.title) }

    // MARK: - Sleep timer

    /// The countdown is in its last seconds and the music fades already. Whoever then wants to hear this song to its end
    /// chose "End of This Song", and the music stopped a moment later all the same.
    func testTheEndOfThisSongIsHeardWhenChosenDuringTheFade() async throws {
        let player = try makePlayer()
        defer { player.stopPlayback() }
        await player.play(tracks: try await writeSongs("One"), startingAt: 0)
        let context = try XCTUnwrap(player.engine.renderContext)
        player.setSleepTimer(minutes: 1)
        player.engine.beginSleepFadeOut(durationSeconds: 5) // as the countdown does
        XCTAssertTrue(context.isSleepFading)
        player.setSleepTimerEndOfSong()
        XCTAssertFalse(context.isSleepFading)
        XCTAssertEqual(player.sleepTimerMode, .endOfSong)
        XCTAssertTrue(player.isPlaying)
    }

    // MARK: - A drive that goes away

    /// Every missing song was started on its own, and each start wrote down the whole queue: 8,000 songs took 46 seconds,
    /// 20,000 more than three minutes, in which nothing on screen moved.
    func testALongQueueWithoutItsDriveIsPassedAtOnce() async throws {
        let player = try makePlayer()
        defer { player.stopPlayback() }
        let there = try await writeSongs("First", "Last")
        let gone = (0..<3_000).map { song("Gone \($0)") }
        await player.play(tracks: [there[0]] + gone + [there[1]], startingAt: 0)
        let revision = player.queueRevision
        let start = ContinuousClock.now
        await player.handleStreamCompleted()
        XCTAssertLessThan(ContinuousClock.now - start, .seconds(3))
        XCTAssertEqual(player.currentTrack?.title, "Last")
        XCTAssertEqual(player.currentQueueIndex, 3_001)
        XCTAssertEqual(player.queueRevision, revision)
        XCTAssertTrue(player.isPlaying)

        // None is left: the queue waits at the first one that is missing.
        await player.play(tracks: [there[0]] + gone, startingAt: 0)
        await player.handleStreamCompleted()
        XCTAssertEqual(player.currentQueueIndex, 1)
        XCTAssertEqual(player.currentTrack?.title, "Gone 0")
        XCTAssertEqual(player.playbackStatus, .stopped)
        XCTAssertNotNil(player.lastPlaybackError)

        // Repeat goes on from the beginning.
        player.repeatMode = .all
        await player.play(tracks: [gone[0], there[0], there[1], gone[1], gone[2]], startingAt: 2)
        await player.handleStreamCompleted()
        XCTAssertEqual(player.currentQueueIndex, 1)
        XCTAssertTrue(player.isPlaying)
    }

    // MARK: - The place in a saved queue

    /// It is noted when a song begins and at a pause. Whoever cleared the queue, took the change of the queue back or saved
    /// it under another name in the middle of an audiobook found the saved queue at the beginning of the chapter.
    func testASavedQueueKeepsItsPlaceHoweverItIsLeft() async throws {
        let songs = try await writeSongs("A", "B", "C", "D")
        for way in 0..<3 {
            let player = try makePlayer()
            defer { player.stopPlayback() }
            await player.play(tracks: Array(songs[2...]), startingAt: 0)
            await player.play(tracks: Array(songs[..<2]), startingAt: 1)
            await player.saveCurrentQueue(named: "Book \(way)")
            let id = try XCTUnwrap(player.activeSavedQueueID)
            player.pausePlayback()
            try await Task.sleep(for: .milliseconds(200))
            await player.waitForPendingQueueWrites()
            player.currentTime = 42

            switch way {
            case 0: player.clearQueue()
            case 1: player.undoLastQueueMutation()
            default: await player.saveCurrentQueue(named: "Copy")
            }
            XCTAssertNotEqual(player.activeSavedQueueID, id)
            await player.waitForPendingQueueWrites()
            let fetched = try await database.fetchSavedQueue(id: id)
            let kept = try XCTUnwrap(fetched)
            XCTAssertEqual(kept.currentPositionSeconds, 42, "way \(way)")
            XCTAssertEqual(kept.currentIndex, 1)
            XCTAssertEqual(kept.trackIDs, songs[..<2].map(\.id))
            XCTAssertEqual(kept.name, "Book \(way)")
        }
    }

    // MARK: - Previews and blind tests

    /// A song tapped in the queue, or a saved queue started in the car, while a preview or a blind test was open: when that
    /// ended, the old queue came back and the music stopped. Pause did nothing until then.
    func testMusicStartedDuringAPreviewStaysWhenThePreviewEnds() async throws {
        let songs = try await writeSongs("A", "B", "C", "D")
        for hasPreview in [true, false] {
            for tapsInQueue in [true, false] {
                let player = try makePlayer()
                defer { player.stopPlayback() }
                await player.play(tracks: Array(songs[..<2]), startingAt: 0)
                await player.saveCurrentQueue(named: "Drive")
                let id = try XCTUnwrap(player.activeSavedQueueID)
                await player.play(tracks: Array(songs[2...]), startingAt: 0)

                var token: UUID?
                var lease: MobilePrivateListenCoordinator.Lease?
                if hasPreview {
                    lease = try await player.privateListen.acquire()
                } else {
                    token = player.beginPrivateAudition()
                }
                XCTAssertFalse(player.isPlaying)
                if tapsInQueue { await player.playQueueIndex(1) } else { await player.resumeSavedQueue(id) }
                let wanted = tapsInQueue ? "D" : "A"
                XCTAssertEqual(player.currentTrack?.title, wanted)
                XCTAssertTrue(player.isPlaying)

                if let token { await player.endPrivateAudition(token: token) }
                if let lease { player.privateListen.release(lease) }
                await player.privateListen.waitForRestoration()
                XCTAssertEqual(player.currentTrack?.title, wanted)
                XCTAssertEqual(titles(player), tapsInQueue ? ["C", "D"] : ["A", "B"])
                XCTAssertTrue(player.isPlaying)
                player.pausePlayback()
                XCTAssertFalse(player.isPlaying)
            }
        }
    }

    // MARK: - Counting plays

    /// The journal knows how long a song was heard. When the song was removed from the queue, a change of the queue was
    /// taken back or a preview was opened, only the half minute was kept after which a play counts.
    func testTheTimeASongWasHeardIsKeptHoweverItEnds() async throws {
        let songs = try await writeSongs("A", "B")
        for way in 0..<3 {
            try await database.clearPlayHistory()
            let player = try makePlayer()
            defer { player.stopPlayback() }
            await player.play(tracks: [songs[1]], startingAt: 0)
            await player.play(tracks: songs, startingAt: 0)
            await player.recordListeningElapsedForTesting(seconds: 31)
            await player.recordListeningElapsedForTesting(seconds: 20)
            switch way {
            case 0: player.removeQueueItem(at: [0])
            case 1: player.undoLastQueueMutation()
            default: _ = player.beginPrivateAudition()
            }
            await player.waitForPendingQueueWrites()
            let plays = try await database.fetchPlayHistory(limit: 5)
            XCTAssertEqual(plays.map(\.trackTitle), ["A"], "way \(way)")
            XCTAssertEqual(plays.first?.durationPlayedSeconds ?? 0, 51, accuracy: 1, "way \(way)")
        }
    }

    /// Half a song, a preview of another one, and the other half: that is one play, not two.
    func testASongInterruptedByAPreviewIsCountedOnce() async throws {
        let songs = try await writeSongs("A", "B")
        let player = try makePlayer()
        defer { player.stopPlayback() }
        await player.play(tracks: songs, startingAt: 0)
        await player.recordListeningElapsedForTesting(seconds: 31)
        await player.endPrivateAudition(token: player.beginPrivateAudition())
        XCTAssertEqual(player.currentTrack?.title, "A")
        await player.recordListeningElapsedForTesting(seconds: 31)
        await player.nextTrack()
        await player.waitForPendingQueueWrites()
        let plays = try await database.fetchPlayHistory(limit: 5)
        XCTAssertEqual(plays.count, 1)
        XCTAssertEqual(plays.first?.durationPlayedSeconds ?? 0, 62, accuracy: 1)
        let counted = try await database.fetchTrack(id: songs[0].id)
        XCTAssertEqual(counted?.playCount, 1)
    }

    /// A heart given on the Mac or in the widget while a blind test was open was gone from the player when the test ended.
    func testAHeartGivenDuringAPreviewStays() async throws {
        let player = try makePlayer()
        defer { player.stopPlayback() }
        let songs = try await writeSongs("One", "Two")
        await player.play(tracks: songs, startingAt: 0)
        let token = player.beginPrivateAudition()
        var loved = songs[0]
        loved.isLoved = true
        player.syncUpdatedTracks([loved])
        await player.endPrivateAudition(token: token)
        XCTAssertEqual(titles(player), ["One", "Two"])
        XCTAssertEqual(player.queue.map(\.isLoved), [true, false])
        XCTAssertTrue(player.isCurrentTrackLoved)
        XCTAssertEqual(player.playbackStatus, .paused)
    }

    /// A song that is in the queue twice was told to the library with the same number of plays twice.
    func testBothCopiesOfASongCount() async throws {
        let one = try await writeSongs("A")[0]
        let player = try makePlayer()
        defer { player.stopPlayback() }
        await player.play(tracks: [one, one], startingAt: 0)
        await player.recordListeningElapsedForTesting(seconds: 31)
        XCTAssertEqual(player.queue.map(\.playCount), [1, 1])
        await player.nextTrack()
        await player.recordListeningElapsedForTesting(seconds: 31)
        XCTAssertEqual(player.currentTrack?.playCount, 2)
        XCTAssertEqual(player.queue.map(\.playCount), [2, 2])
        let counted = try await database.fetchTrack(id: one.id)
        XCTAssertEqual(counted?.playCount, 2)
    }

    // MARK: - Radio

    /// Getting into the car with the radio on: the song paused long before started and silenced the station.
    func testTheCarDoesNotReplaceTheStationWithAPausedSong() async throws {
        let player = try makePlayer()
        defer { player.stopPlayback() }
        let radio = MobileRadioStore(userDefaults: try XCTUnwrap(UserDefaults(suiteName: "audio.sonokeep.tests.\(UUID().uuidString)")))
        radio.attach(playback: player)
        await player.play(tracks: try await writeSongs("A"), startingAt: 0)
        player.pausePlayback()
        player.setBluetoothAutoResume(true, forDeviceName: "Car")
        radio.player.play(station: InternetRadioStation(name: "Night Radio", streamURL: "https://radio.invalid/live.mp3"))
        player.handleRouteChange(kind: .carPlay, name: "Car", reason: .newDeviceAvailable)
        XCTAssertFalse(player.isPlaying)
        XCTAssertTrue(radio.isOn)

        // Headphones taken off pause the station. The car started the song all the same then, and the station was gone.
        radio.answer(.pause)
        player.handleRouteChange(kind: .speaker, name: "iPhone", reason: .oldDeviceUnavailable)
        player.handleRouteChange(kind: .carPlay, name: "Car", reason: .newDeviceAvailable)
        XCTAssertFalse(player.isPlaying)
        XCTAssertNotNil(radio.player.systemStation)

        // Without the radio the song goes on by itself, as before.
        radio.stop()
        player.handleRouteChange(kind: .speaker, name: "iPhone", reason: .oldDeviceUnavailable)
        player.handleRouteChange(kind: .carPlay, name: "Car", reason: .newDeviceAvailable)
        XCTAssertTrue(player.isPlaying)
    }

    // MARK: - Practice

    /// Next on the Lock Screen while a passage was practised slowly: all the songs after it stayed slow, and the button that
    /// brings back the normal speed was gone.
    func testTheNextSongIsNotSlowAfterPractising() async throws {
        let songs = try await writeSongs("A", "B")
        let player = try makePlayer()
        defer { player.stopPlayback() }
        await player.play(tracks: songs, startingAt: 0)
        let loop = TrackPracticeLoop(trackID: songs[0].id, trackPath: songs[0].filePath, name: "Solo", startSeconds: 5, endSeconds: 10)
        try await player.armPractice(loop, drive: PracticeDrive(mode: .lock, rate: 0.7), plan: nil)
        XCTAssertEqual(player.engine.practiceDrive.rate, 0.7)
        await player.nextTrack()
        XCTAssertEqual(player.currentTrack?.title, "B")
        XCTAssertFalse(player.engine.isEngineLoopArmed)
        XCTAssertEqual(player.engine.practiceDrive, .unity)
        XCTAssertEqual(player.engine.effectivePracticeRatios.effectiveMediaRate, 1)
    }

    // MARK: - Undo

    /// The song kept the heart, the tags and the path from before it was removed. After its folder had moved it could not
    /// be played any more.
    func testUndoBringsASongBackAsItIsNow() async throws {
        let songs = try await writeSongs("A", "B", "C")
        let player = try makePlayer()
        defer { player.stopPlayback() }
        await player.play(tracks: songs, startingAt: 0)
        player.removeQueueItem(at: [1])
        var changed = songs[1]
        changed.title = "New"
        changed.isLoved = true
        changed.filePath = folder.appendingPathComponent("Elsewhere.wav").path
        try FileManager.default.moveItem(atPath: songs[1].filePath, toPath: changed.filePath)
        player.syncUpdatedTracks([changed])
        player.undoLastQueueMutation()
        XCTAssertEqual(titles(player), ["A", "New", "C"])
        XCTAssertTrue(player.queue[1].isLoved)
        await player.nextTrack()
        XCTAssertTrue(player.isPlaying)
        XCTAssertNil(player.lastPlaybackError)
        XCTAssertTrue(player.isCurrentTrackLoved)

        // The same for Redo.
        player.undoLastQueueMutation()
        player.enqueueNext([changed])
        player.undoLastQueueMutation()
        changed.title = "Newest"
        player.syncUpdatedTracks([changed])
        player.redoLastQueueMutation()
        XCTAssertTrue(player.queue.filter { $0.id == changed.id }.allSatisfy { $0.title == "Newest" })
    }

    /// An album session that begins with an empty queue. Undo brought the cleared queue back, and the session went on over
    /// it: shuffle, repeat and crossfade stayed locked for music that has nothing to do with the album.
    func testUndoOfAClearedQueueEndsTheAlbumSessionThatCameAfterIt() async throws {
        let songs = try await writeSongs("A", "B", "C", "D")
        let player = try makePlayer()
        defer { player.stopPlayback() }
        player.crossfadeEnabled = true
        await player.play(tracks: Array(songs[..<2]), startingAt: 0)
        player.clearQueue()
        await player.albumSessionController.startSession(
            albumKey: "key", albumTitle: "Album", albumArtist: "Artist", tracks: Array(songs[2...]), playback: player
        )
        XCTAssertTrue(player.albumSessionController.isSessionActive)
        XCTAssertFalse(player.crossfadeEnabled)
        XCTAssertFalse(player.canRedoQueueMutation)
        player.undoLastQueueMutation()
        XCTAssertEqual(titles(player), ["A", "B"])
        XCTAssertFalse(player.albumSessionController.isSessionActive)
        XCTAssertTrue(player.crossfadeEnabled)
    }

    // MARK: - A saved queue deleted elsewhere

    /// Deleted on the Mac and synced: its name stayed over the songs, also after the next start of the app.
    func testTheNameOfADeletedSavedQueueLeavesThePlayer() async throws {
        let player = try makePlayer()
        defer { player.stopPlayback() }
        await player.play(tracks: try await writeSongs("A", "B"), startingAt: 0)
        await player.saveCurrentQueue(named: "Drive")
        let id = try XCTUnwrap(player.activeSavedQueueID)
        try await Task.sleep(for: .milliseconds(200))
        try await database.deleteSavedQueue(id: id)
        await player.nextTrack()
        for _ in 0..<200 where player.activeSavedQueueID != nil || player.queueSourceLabel != nil {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertNil(player.activeSavedQueueID)
        XCTAssertNil(player.queueSourceLabel)
        XCTAssertTrue(player.savedQueues.isEmpty)
        XCTAssertEqual(titles(player), ["A", "B"])
    }
}

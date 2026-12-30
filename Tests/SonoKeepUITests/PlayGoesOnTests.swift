import AppKit
import Darwin
import XCTest
import SonoKeepTestSupport
@testable import SonoKeepAudio
@testable import SonoKeepCore
@testable import SonoKeepIntegrations
@testable import SonoKeepUI

/// Where the music goes on after Stop, Undo, a restored session, a cleared queue and the radio.
@MainActor
final class PlayGoesOnTests: XCTestCase {
    private var state: AppState!
    private var folder: URL!
    private var songs: [Track] = []

    override func setUp() async throws {
        try await super.setUp()
        folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("SonoKeepPlayGoesOn-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let made = folder!
        addTeardownBlock { try? FileManager.default.removeItem(at: made) }
        state = AppState(appDataDirectory: made, inMemory: true, launchOverrides: LaunchOverrides(suppressOnboarding: true))
        await state.ensureBootstrapped()
        state.volume = 0
    }

    override func tearDown() async throws {
        state?.internetRadioPlayer.stop()
        state?.playbackEngine.stop()
        state = nil
        try await super.tearDown()
    }

    /// Files that do not exist: the queue can be followed, nothing is heard.
    private func addSilentRows(_ count: Int, offline: Set<Int> = []) async throws {
        songs = MacRobot.songs(count)
        for index in offline { songs[index].isOffline = true }
        try await state.database.upsertTracks(songs)
        await state.reloadTracksFromDatabase()
    }

    /// Real silent files.
    private func addRealSongs(seconds: [Double]) async throws {
        try XCTSkipIf(CoreAudioDeviceManager().defaultOutputDevice() == nil, "Needs an audio output")
        songs = []
        for (index, length) in seconds.enumerated() {
            let url = folder.appendingPathComponent("\(index + 1).wav")
            try TestFixtures.writeSilentWAV(to: url, durationSeconds: length)
            songs.append(Track(
                filePath: url.path, format: .wav, sampleRate: 44_100, bitDepth: 16, channels: 2,
                durationSeconds: length, isLossless: true, title: "Song \(index + 1)", artists: ["Artist"],
                album: "Album \(index + 1)", albumArtists: ["Artist"], trackNumber: 1
            ))
        }
        try await state.database.upsertTracks(songs)
    }

    private func pause(_ seconds: Double) async {
        try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
    }

    /// The third song was clicked; the first is on a drive that is away.
    func testTheClickedSongStartsAlthoughOneBeforeItIsOffline() async throws {
        try await addSilentRows(4, offline: [0])
        await state.playTracks(songs, startAt: 2)
        XCTAssertEqual(state.queueManager.queue, [songs[1].id, songs[2].id, songs[3].id])
        XCTAssertEqual(state.queueManager.currentIndex, 1)
    }

    /// The phone pauses when the Mac takes its music over. When no song starts here, it has to go on.
    func testMusicFromThePhoneThatCannotStartHereIsNotTakenOver() async throws {
        try await addSilentRows(2)
        let answer = await state.applyStudioLinkHandoff(StudioLinkHandoffPayload(
            originDeviceName: "iPhone", queueTrackIDs: songs.map(\.id), currentIndex: 0, positionSeconds: 0, isPlaying: true
        ))
        XCTAssertEqual(answer.controlAck?.accepted, false)
    }

    /// The song at 0:40 is only on the phone.
    func testThePlaceInASongOfThePhoneIsNotUsedForAnotherSong() async throws {
        try await addSilentRows(2)
        let answer = await state.applyStudioLinkHandoff(StudioLinkHandoffPayload(
            originDeviceName: "iPhone", queueTrackIDs: [UUID()] + songs.map(\.id), currentIndex: 0, positionSeconds: 40, isPlaying: false
        ))
        XCTAssertEqual(answer.controlAck?.accepted, true)
        XCTAssertEqual(state.currentTrack?.id, songs[0].id)
        XCTAssertEqual(state.currentTimeSeconds, 0, accuracy: 0.1)
    }

    func testASessionComesBackAtItsSongAlthoughOneBeforeItIsGone() async throws {
        try await addSilentRows(4, offline: [0])
        let session = SavedQueue(name: "Evening", trackIDs: songs.map(\.id), currentIndex: 2, currentPositionSeconds: 0)
        try await state.database.upsertSavedQueue(session)
        let isBack = await state.restoreListeningSession(id: session.id, autoPlay: false)
        XCTAssertTrue(isBack)
        XCTAssertEqual(state.currentTrack?.id, songs[2].id)
        XCTAssertEqual(state.queueManager.currentTrackID, songs[2].id)
    }

    /// The song waited at 0:50 and was never heard. Next counted it as skipped.
    func testNextPastAWaitingSongIsNoSkip() async throws {
        songs = MacRobot.songs(2)
        for index in songs.indices { songs[index].durationSeconds = 200 }
        try await state.database.upsertTracks(songs)
        let session = SavedQueue(name: "Evening", trackIDs: songs.map(\.id), currentIndex: 0, currentPositionSeconds: 50)
        try await state.database.upsertSavedQueue(session)
        await state.restoreListeningSession(id: session.id, autoPlay: false)
        XCTAssertEqual(state.currentTimeSeconds, 50, accuracy: 0.1)
        await state.nextTrack()
        XCTAssertEqual(state.queueManager.currentIndex, 1)
        let stored = try await state.database.fetchTrack(id: songs[0].id)
        XCTAssertEqual(stored?.skipCount, 0)
    }

    /// The player went on showing 0:50 without a song.
    func testThePlaceOfAWaitingSongGoesWithTheSong() async throws {
        try await addSilentRows(2)
        songs[0].durationSeconds = 200
        try await state.database.upsertTracks(songs)
        let session = SavedQueue(name: "Evening", trackIDs: songs.map(\.id), currentIndex: 0, currentPositionSeconds: 50)
        try await state.database.upsertSavedQueue(session)
        await state.restoreListeningSession(id: session.id, autoPlay: false)
        XCTAssertEqual(state.currentTimeSeconds, 50, accuracy: 0.1)
        await state.removeTracksFromLibrary([songs[0].id])
        XCTAssertNil(state.currentTrack)
        XCTAssertEqual(state.currentTimeSeconds, 0)
    }

    /// Repeat was switched on after the queue had been replaced. The button still shows it, so it has to work.
    func testUndoOfAReplacedQueueLeavesRepeatAsItIs() async throws {
        try await addSilentRows(6)
        state.queueManager.replaceQueue([songs[4].id, songs[5].id], startAt: 0)
        state.syncQueueSnapshot()
        await state.playTracks(Array(songs[0..<3]))
        state.repeatMode = .all
        let isBack = await state.undoLastQueueReplacement()
        XCTAssertTrue(isBack)
        XCTAssertEqual(state.queueManager.queue, [songs[4].id, songs[5].id])
        XCTAssertEqual(state.repeatMode, .all)
        XCTAssertEqual(state.queueManager.repeatMode, .all)
    }

    /// Stop After This Song has stopped the music. Switched on again before pressing Play, it means the next song.
    func testPlayGoesOnWhenStopAfterThisSongIsSwitchedOnAgain() async throws {
        try await addSilentRows(3)
        state.queueManager.replaceQueue([songs[0].id, songs[1].id], startAt: 0)
        state.syncQueueSnapshot()
        state.currentTrack = songs[0]
        state.stopAfterCurrent = true
        await state.handleTrackDidFinish(songs[0])
        XCTAssertFalse(state.stopAfterCurrent)
        XCTAssertEqual(state.queueManager.currentIndex, 0)
        state.stopAfterCurrent = true
        XCTAssertTrue(state.continueStoppedQueue())
        await eventually(within: 3) { self.state.queueManager.currentIndex == 1 }
        XCTAssertEqual(state.queueManager.currentIndex, 1)
    }

    /// The same when nothing was played yet and songs were only added to the queue. The first press of Play did nothing.
    func testStopAfterThisSongBeforeTheFirstSongMeansThatSong() async throws {
        try await addSilentRows(2)
        state.stopAfterCurrent = true
        state.queueManager.append([songs[0].id])
        state.syncQueueSnapshot()
        XCTAssertTrue(state.continueStoppedQueue())
        await eventually(within: 3) { self.state.queueManager.currentIndex == 0 }
        XCTAssertEqual(state.queueManager.currentIndex, 0)
        XCTAssertTrue(state.stopAfterCurrent)
    }

    func testRestartAfterStopKeepsTheQueue() async throws {
        try await addSilentRows(3)
        state.queueManager.replaceQueue(songs.map(\.id), startAt: 1)
        state.syncQueueSnapshot()
        state.currentTrack = songs[1]
        await state.restartCurrentTrack()
        XCTAssertEqual(state.queueManager.queue, songs.map(\.id))
        XCTAssertEqual(state.queueManager.currentIndex, 1)
    }

    /// The queue then stands on the song before the removed one. Restarting that one played it, but no row was marked.
    func testRestartOfTheSongBeforeARemovedOneMarksIt() async throws {
        try await addSilentRows(3)
        state.queueManager.replaceQueue(songs.map(\.id), startAt: 1)
        state.currentTrack = songs[1]
        state.playbackStatus = .playing
        state.removeQueueItem(at: 1)
        XCTAssertNil(state.queueManager.playingIndex)
        await state.restartTrack(songs[0])
        XCTAssertNotNil(state.queueManager.playingIndex)
        XCTAssertEqual(state.queueManager.currentTrackID, songs[0].id)
        state.playbackStatus = .stopped
    }

    /// The playing song was taken out of the queue, then Auto-DJ is switched on: the first song waiting is still the next one.
    func testAutoDJDoesNotSkipTheFirstWaitingSong() async throws {
        try await addSilentRows(12)
        state.queueManager.replaceQueue([songs[0].id, songs[1].id, songs[2].id], startAt: 0)
        state.currentTrack = songs[0]
        state.playbackStatus = .playing
        state.removeQueueItem(at: 0)
        XCTAssertEqual(state.queueManager.trackIDWhenSongEnds, songs[1].id)
        await state.startContinuousAutoDJ(seed: .neverPlayed)
        XCTAssertGreaterThan(state.queueManager.queue.count, 2)
        XCTAssertEqual(state.queueManager.trackIDWhenSongEnds, songs[1].id)
        state.playbackStatus = .stopped
    }

    /// The queue had been played to its end. Auto-DJ and Play Mix played its last song once more before the new ones.
    func testAutoDJAfterTheEndOfTheQueueGoesOnWithNewSongs() async throws {
        try await addSilentRows(12)
        state.queueManager.replaceQueue([songs[0].id, songs[1].id], startAt: 1)
        state.syncQueueSnapshot()
        state.currentTrack = songs[1]
        await state.handleTrackDidFinish(songs[1])
        XCTAssertEqual(state.queueManager.currentIndex, 1)
        await state.startContinuousAutoDJ(seed: .neverPlayed)
        XCTAssertGreaterThan(state.queueManager.queue.count, 2)
        let goesOn = await eventually(within: 3) { (self.state.queueManager.currentIndex ?? 0) > 1 }
        XCTAssertTrue(goesOn)
    }

    /// Auto-DJ only added songs when one had ended. With Next, or a click on the last row, the music ran out.
    func testAutoDJAddsSongsWhenGoingOnWithNext() async throws {
        try await addSilentRows(40)
        state.updateAutoDJRules {
            $0.refillBatchSize = 5
            $0.refillThreshold = 3
            $0.minRating = 0
            $0.recentlyPlayedHours = 0
            $0.artistSeparation = 0
        }
        state.queueManager.replaceQueue([songs[0].id, songs[1].id], startAt: 0)
        state.syncQueueSnapshot()
        state.currentTrack = songs[0]
        state.playbackStatus = .playing
        await state.startContinuousAutoDJ(seed: .neverPlayed)
        XCTAssertEqual(state.autoDJRunState, .running)
        let before = state.queueManager.queue.count
        XCTAssertEqual(before, 7)
        for _ in 0..<4 { await state.nextTrack() }
        let hasMore = await eventually(within: 5) { self.state.queueManager.queue.count > before }
        XCTAssertTrue(hasMore)

        let filled = state.queueManager.queue.count
        await state.jumpToQueueIndex(filled - 1)
        let hasMoreAgain = await eventually(within: 5) { self.state.queueManager.queue.count > filled }
        XCTAssertTrue(hasMoreAgain)
    }

    /// The rows after the playing song were taken out one by one. At its end the music stopped, and then the new songs came.
    func testAutoDJIsWaitedForAtTheEndOfTheQueue() async throws {
        try await addSilentRows(40)
        state.updateAutoDJRules {
            $0.refillBatchSize = 5
            $0.minRating = 0
            $0.recentlyPlayedHours = 0
            $0.artistSeparation = 0
        }
        state.queueManager.replaceQueue([songs[0].id, songs[1].id], startAt: 0)
        state.syncQueueSnapshot()
        state.currentTrack = songs[0]
        state.playbackStatus = .playing
        await state.startContinuousAutoDJ(seed: .neverPlayed)
        while state.queueManager.queue.count > 1 { state.removeQueueItem(at: 1) }
        XCTAssertEqual(state.autoDJRunState, .running)
        await state.handleTrackDidFinish(songs[0])
        XCTAssertGreaterThan(state.queueManager.currentIndex ?? 0, 0)
        state.playbackStatus = .stopped
    }

    /// A hotkey or a remote control for Previous put the song that was paused for the radio back to its beginning.
    func testPreviousWhileTheRadioIsHeardLeavesThePausedSong() async throws {
        songs = MacRobot.songs(2)
        for index in songs.indices { songs[index].durationSeconds = 200 }
        try await state.database.upsertTracks(songs)
        let session = SavedQueue(name: "Evening", trackIDs: songs.map(\.id), currentIndex: 1, currentPositionSeconds: 50)
        try await state.database.upsertSavedQueue(session)
        await state.restoreListeningSession(id: session.id, autoPlay: false)
        state.playInternetRadioStation(InternetRadioStation(name: "Nowhere", streamURL: "https://radio.invalid/stream"))
        XCTAssertTrue(state.internetRadioPlayer.isOn)
        await state.previousTrack()
        state.seekRelative(by: 30)
        XCTAssertEqual(state.currentTimeSeconds, 50, accuracy: 0.1)
        XCTAssertEqual(state.queueManager.currentIndex, 1)
        state.internetRadioPlayer.stop()
        await state.previousTrack()
        XCTAssertEqual(state.currentTimeSeconds, 0, accuracy: 0.1)
    }

    /// Playback Follows Cursor: the song after this one in the queue stayed ready to join, so with a crossfade it was mixed in
    /// before the song that was selected meanwhile.
    func testASongSelectedMeanwhileTakesThePlaceOfTheOneMadeReady() async throws {
        try await addSilentRows(4)
        defer { state.setPlaybackFollowsCursor(false) }
        state.setPlaybackFollowsCursor(true)
        state.queueManager.replaceQueue([songs[0].id, songs[1].id], startAt: 0)
        state.syncQueueSnapshot()
        state.currentTrack = songs[0]
        state.playbackStatus = .playing
        state.selectedTrackIDs = [songs[0].id]
        XCTAssertEqual(state.playbackEngine.nextTrack?.id, songs[1].id)
        state.selectedTrackIDs = [songs[3].id]
        XCTAssertNil(state.playbackEngine.nextTrack)
        state.selectedTrackIDs = [songs[1].id]
        XCTAssertEqual(state.playbackEngine.nextTrack?.id, songs[1].id)
        state.playbackStatus = .stopped
    }

    /// A drive went away after its songs were queued. The music stopped at the third of them, and Next at the first, although
    /// a song on another drive came after them.
    func testSongsOfADriveThatIsAwayArePassedOver() async throws {
        try await addSilentRows(6, offline: [1, 2, 3, 4])
        state.queueManager.replaceQueue(songs.map(\.id), startAt: 0)
        state.syncQueueSnapshot()
        state.currentTrack = songs[0]
        await state.handleTrackDidFinish(songs[0])
        XCTAssertEqual(state.queueManager.currentIndex, 5)

        state.queueManager.replaceQueue(songs.map(\.id), startAt: 0)
        state.syncQueueSnapshot()
        await state.nextTrack()
        XCTAssertEqual(state.queueManager.currentIndex, 5)

        // Nothing else follows: that is said.
        state.queueManager.replaceQueue(songs.prefix(5).map(\.id), startAt: 0)
        state.syncQueueSnapshot()
        state.toast = nil
        await state.nextTrack()
        XCTAssertEqual(state.toast?.isError, true)
        XCTAssertEqual(state.playbackEngine.status, .stopped)
        XCTAssertEqual(state.queueManager.currentIndex, 0)
        state.toast = nil
        await state.handleTrackDidFinish(songs[0])
        XCTAssertEqual(state.queueManager.currentIndex, 0)
        XCTAssertEqual(state.toast?.isError, true)
    }

    /// The song played, was taken out of the queue and stopped. Play then began the song before it.
    func testPlayAfterStopGoesOnBehindASongTakenOut() async throws {
        try await addSilentRows(3)
        state.queueManager.replaceQueue(songs.map(\.id), startAt: 1)
        state.currentTrack = songs[1]
        state.removeQueueItem(at: 1)
        XCTAssertTrue(state.continueStoppedQueue())
        let goesOn = await eventually(within: 3) { self.state.queueManager.currentTrackID == self.songs[2].id }
        XCTAssertTrue(goesOn)
    }

    /// The same with the last song and Repeat All: the first one comes next. Play began the song before it.
    func testPlayAfterStopGoesOnAtTheTopWithRepeatAll() async throws {
        try await addSilentRows(3)
        state.repeatMode = .all
        state.queueManager.replaceQueue(songs.map(\.id), startAt: 2)
        XCTAssertEqual(state.queueManager.repeatMode, .all)
        state.currentTrack = songs[2]
        state.removeQueueItem(at: 2)
        XCTAssertTrue(state.continueStoppedQueue())
        let goesOn = await eventually(within: 3) { self.state.queueManager.currentTrackID == self.songs[0].id }
        XCTAssertTrue(goesOn)
    }

    /// The music was paused and its song taken out of the queue. Then another list was started by mistake. After Undo that
    /// one played on, although the queue it had replaced was silent.
    func testUndoOfAReplacedQueueThatWasPausedIsSilent() async throws {
        try await addSilentRows(5)
        state.queueManager.replaceQueue(songs.prefix(3).map(\.id), startAt: 1)
        state.currentTrack = songs[1]
        state.removeQueueItem(at: 1)
        await state.playTracks([songs[3], songs[4]])
        state.currentTrack = songs[3]
        let isBack = await state.undoLastQueueReplacement()
        XCTAssertTrue(isBack)
        XCTAssertEqual(state.queueManager.queue, [songs[0].id, songs[2].id])
        XCTAssertEqual(state.queueManager.playingIndex, 1)
        XCTAssertEqual(state.currentTrack?.id, songs[2].id, "The song after the one that was taken out waits")
        XCTAssertEqual(state.playbackEngine.status, .stopped)
    }

    /// Undo while the added song plays. It went back to the song that had played when it was added, and that and the ones
    /// after it came a second time.
    func testUndoOfAddToQueueWhileTheAddedSongPlays() async throws {
        try await addSilentRows(4)
        state.queueManager.replaceQueue(songs.prefix(3).map(\.id), startAt: 0)
        state.currentTrack = songs[0]
        state.appendToQueue([songs[3]])
        state.queueManager.jumpTo(index: 3)
        state.currentTrack = songs[3]
        await state.undoQueueMutation()
        XCTAssertEqual(state.queueManager.queue, songs.prefix(3).map(\.id))
        XCTAssertNil(state.queueManager.playingIndex, "No other song is marked as playing")
        XCTAssertNil(state.queueManager.trackIDWhenSongEnds)
        await state.redoQueueMutation()
        XCTAssertEqual(state.queueManager.queue, songs.map(\.id))
        XCTAssertEqual(state.queueManager.playingIndex, 3)
    }

    /// The same when Auto-DJ or another window has changed the queue since.
    func testUndoAfterAnotherChangeWhileTheSongPlays() async throws {
        try await addSilentRows(4)
        let ids = songs.map(\.id)
        // The added song is the only one before the new ones. The first of those was skipped.
        state.appendToQueue([songs[0]])
        state.queueManager.jumpTo(index: 0)
        state.currentTrack = songs[0]
        state.queueManager.append([ids[1], ids[2]])
        await state.undoQueueMutation()
        XCTAssertEqual(state.queueManager.queue, [ids[1], ids[2]])
        XCTAssertNil(state.queueManager.playingIndex)
        XCTAssertEqual(state.queueManager.trackIDWhenSongEnds, ids[1])

        // The playing song was taken out and comes back. It played a second time.
        state.queueManager.replaceQueue([ids[0], ids[1], ids[2]], startAt: 1)
        state.currentTrack = songs[1]
        state.removeQueueItem(at: 1)
        state.queueManager.append([ids[3]])
        await state.undoQueueMutation()
        XCTAssertEqual(state.queueManager.queue, ids)
        XCTAssertEqual(state.queueManager.playingIndex, 1)
        XCTAssertEqual(state.queueManager.trackIDWhenSongEnds, ids[2])
    }

    /// Undo with nothing played in between: the queue stands where it stood before the edit.
    func testUndoLeavesThePlaceOfASongThatWasTakenOut() async throws {
        try await addSilentRows(3)
        let ids = songs.map(\.id)
        // The playing song is in the queue a second time. That copy counted as the playing one, and the song before it was skipped.
        state.queueManager.replaceQueue([ids[0], ids[1], ids[0]], startAt: 0)
        state.currentTrack = songs[0]
        state.removeQueueItem(at: 0)
        state.appendToQueue([songs[2]])
        await state.undoQueueMutation()
        XCTAssertEqual(state.queueManager.queue, [ids[1], ids[0]])
        XCTAssertNil(state.queueManager.playingIndex)
        XCTAssertEqual(state.queueManager.trackIDWhenSongEnds, ids[1])

        // The last song plays and is taken out, then the heard one before it. That one came again after Undo.
        state.queueManager.replaceQueue(ids, startAt: 2)
        state.currentTrack = songs[2]
        state.removeQueueItem(at: 2)
        state.removeQueueItem(at: 1)
        await state.undoQueueMutation()
        XCTAssertEqual(state.queueManager.queue, [ids[0], ids[1]])
        XCTAssertNil(state.queueManager.trackIDWhenSongEnds)
        await state.undoQueueMutation()
        XCTAssertEqual(state.queueManager.queue, ids)
        XCTAssertEqual(state.queueManager.playingIndex, 2)
    }

    /// The time belongs to the playing song. Taken out of the queue, it gave its time to the song before it.
    func testASongTakenOutOfTheQueueLeavesNoPlaceToAnother() async throws {
        try await addSilentRows(4)
        state.queueManager.replaceQueue(songs.prefix(3).map(\.id), startAt: 1)
        state.currentTrack = songs[1]
        state.playbackProgress.currentTimeSeconds = 90
        state.removeQueueItem(at: 1)
        let made = await state.saveCurrentQueueAsSession(name: "Evening")
        let session = try XCTUnwrap(made)
        XCTAssertEqual(session.trackIDs[session.currentIndex], songs[2].id)
        XCTAssertEqual(session.currentPositionSeconds, 0)

        state.playbackStatus = .playing
        await state.playTracks([songs[3], songs[0]])
        let isBack = await state.undoLastQueueReplacement()
        XCTAssertTrue(isBack)
        XCTAssertEqual(state.queueManager.queue, [songs[0].id, songs[2].id])
        XCTAssertEqual(state.queueManager.currentTrackID, songs[2].id, "The song after the one that was taken out")
        state.playbackStatus = .stopped
    }

    /// Headphones and Shortcuts send Play instead of the button's Play/Pause. The songs of a large library are not in memory.
    func testPlayFromOutsideStartsASongInALargeLibrary() async throws {
        state.virtualizationThreshold = 1
        try await addSilentRows(5)
        state.navigate(to: .allTracks)
        await eventually { self.state.virtualizedRowCount == 5 }
        XCTAssertTrue(state.queueManager.queue.isEmpty)
        await state.handlePlay()
        await eventually { !self.state.queueManager.queue.isEmpty }
        XCTAssertEqual(state.queueManager.queue.count, 5)
    }

    /// Each jump after Stop put one more copy of the song into the queue.
    func testABookmarkOfTheStoppedSongAddsNoCopy() async throws {
        try await addSilentRows(3)
        state.queueManager.replaceQueue(songs.map(\.id), startAt: 0)
        state.syncQueueSnapshot()
        state.currentTrack = songs[0]
        await state.jumpToBookmark(TrackBookmark(trackID: songs[0].id, trackPath: songs[0].filePath, positionSeconds: 5, name: "Solo"))
        XCTAssertEqual(state.queueManager.queue, songs.map(\.id))
        XCTAssertEqual(state.queueManager.currentIndex, 0)
    }

    /// The volume shortcut works everywhere, also while the sound is off. The menu switches it on again, the shortcut did not.
    func testTheVolumeShortcutEndsMute() {
        state.volume = 0.5
        state.isMuted = true
        state.performCommand(.volumeUp, triggeredGlobally: true)
        XCTAssertFalse(state.isMuted)
        XCTAssertEqual(state.volume, 0.55, accuracy: 0.001)
        state.volume = 0
    }

    /// A DSD song that is only paused kept the volume locked, and the radio stayed as quiet as it was.
    func testTheRadioCanBeTurnedUpAfterADSDSong() {
        state.playbackEngine.setDoPActiveForTesting(true)
        state.volume = 0.3
        state.setVolume(0.6)
        XCTAssertEqual(state.volume, 0.3, accuracy: 0.001)
        state.playInternetRadioStation(InternetRadioStation(name: "Nowhere", streamURL: "https://radio.invalid/stream"))
        XCTAssertTrue(state.internetRadioPlayer.isOn)
        state.setVolume(0.6)
        XCTAssertEqual(state.volume, 0.6, accuracy: 0.001)
        state.internetRadioPlayer.stop()
        state.playbackEngine.setDoPActiveForTesting(false)
        state.volume = 0
    }

    /// Opening a pipe waits until somebody writes to it, as with a drive that has to start first.
    private func addSongsThatOpenSlowly(_ count: Int) async throws {
        songs = MacRobot.songs(count)
        for index in songs.indices {
            songs[index].filePath = folder.appendingPathComponent("\(index).flac").path
            XCTAssertEqual(mkfifo(songs[index].filePath, 0o600), 0)
        }
        // Whoever still waits at a pipe afterwards, such as the waveform of a song on the player, keeps a thread. Three of them
        // on a small machine, and nothing that is awaited comes back. So all are opened in the end, by a timer that needs none.
        let pipes = songs.map(\.filePath)
        @Sendable func openAll() {
            let open = pipes.filter { FileManager.default.fileExists(atPath: $0) }.map { Darwin.open($0, O_RDWR) }
            Thread.sleep(forTimeInterval: 0.2)
            for pipe in open { close(pipe) }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 8) { openAll() }
        addTeardownBlock { openAll() }
        try await state.database.upsertTracks(songs)
        await state.reloadTracksFromDatabase()
    }

    private func letOpen(_ song: Track) {
        let pipe = open(song.filePath, O_RDWR)
        try? FileManager.default.removeItem(atPath: song.filePath)
        // Closed at once, a reader that has not woken up yet finds nobody at the other end again and waits for ever.
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.5) { close(pipe) }
    }

    /// Clicks on songs of a drive that does not answer, with the words of each one on the page. Every song kept one of the few
    /// threads that everything awaited shares. On a Mac with three cores the second click held up the whole app.
    func testClicksOnADriveThatDoesNotAnswerLeaveTheAppItsThreads() async throws {
        try await addSongsThatOpenSlowly(max(5, ProcessInfo.processInfo.activeProcessorCount + 1))
        let player = state!
        // Whatever happens below, the pipes open in the end and nobody waits for ever.
        let paths = songs.map(\.filePath)
        DispatchQueue.global().asyncAfter(deadline: .now() + 30) {
            let pipes = paths.map { open($0, O_RDWR) }
            for path in paths { unlink(path) }
            Thread.sleep(forTimeInterval: 0.5)
            for pipe in pipes where pipe >= 0 { close(pipe) }
        }
        // `Task.sleep` needs one of those threads itself, so the test waits without it.
        func rest(_ seconds: Double) async {
            await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
                DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { done.resume() }
            }
        }
        var clicks: [Task<Void, Never>] = []
        for song in songs {
            clicks.append(Task { await player.playTracks([song]) })
            clicks.append(Task { _ = await player.loadLyrics(for: song) })
            await rest(0.2)
        }
        let isOpening = player.playbackEngine.status == .loading
        let slept = Done(), read = Done()
        let first = songs[0].id
        clicks.append(Task {
            try? await Task.sleep(for: .milliseconds(20))
            slept.next = true
        })
        clicks.append(Task.detached(priority: .userInitiated) {
            let song = try? await player.database.fetchTrack(id: first)
            await MainActor.run { read.next = song != nil }
        })
        for _ in 0..<40 where !(slept.next && read.next) { await rest(0.05) }
        let hasSlept = slept.next, hasRead = read.next
        XCTAssertTrue(FileManager.default.fileExists(atPath: paths[0]), "The pipes were opened before the answers came")
        for song in songs { letOpen(song) }
        for click in clicks { await click.value }
        try XCTSkipIf(!isOpening, "Opening the pipe did not wait")
        XCTAssertTrue(hasSlept, "Task.sleep did not come back")
        XCTAssertTrue(hasRead, "The library did not answer")
    }

    /// Stop was pressed while the next song was still opening. The player took that for a damaged song and went on with the one after it.
    func testStopWhileTheNextSongOpensStays() async throws {
        try await addSongsThatOpenSlowly(3)
        state.queueManager.replaceQueue(songs.map(\.id), startAt: 0)
        state.syncQueueSnapshot()
        state.currentTrack = songs[0]
        let goingOn = Task { await state.handleTrackDidFinish(songs[0]) }
        await eventually { self.state.playbackEngine.status == .loading }
        await pause(0.2)
        guard state.playbackEngine.status == .loading else { throw XCTSkip("Opening the pipe did not wait") }
        XCTAssertEqual(state.queueManager.currentIndex, 1)
        await state.handleStop()
        letOpen(songs[1])
        await goingOn.value
        await pause(0.2)
        XCTAssertEqual(state.playbackEngine.status, .stopped)
        XCTAssertEqual(state.queueManager.currentIndex, 1, "No other song is tried after Stop")
        letOpen(songs[2])
    }

    /// In a large library a song is looked up in the database first, which can take seconds during a scan. Stop was forgotten
    /// when the answer came, and the music began.
    func testStopWhileTheSongIsLookedUpStays() async throws {
        songs = MacRobot.songs(1)
        try await state.database.upsertTracks(songs)
        state.queueManager.replaceQueue([songs[0].id], startAt: 0)
        let before = state.playbackCommandCount
        let starting = Task { await state.startPlaybackOfCurrentQueueTrack() }
        await yieldUntil { state.playbackCommandCount != before }
        state.stopPlayback()
        let started = await starting.value
        XCTAssertFalse(started)
        XCTAssertNil(state.currentTrack, "The song was opened after Stop")
    }

    /// An album or a playlist is looked up too before it plays, and Stop was forgotten there. A song that ends meanwhile
    /// must not cancel it.
    func testStopWhileAnAlbumIsLookedUpStays() async throws {
        let found = MacRobot.songs(2)
        let player = state!
        var songs = await player.songsUnlessStopped { player.stopPlayback(); return found }
        XCTAssertEqual(songs, [], "Stop")
        songs = await player.songsUnlessStopped { await player.handleStop(); return found }
        XCTAssertEqual(songs, [], "Stop in the menu")
        songs = await player.songsUnlessStopped { player.playbackCommandCount &+= 1; return found }
        XCTAssertEqual(songs, found, "The song before ended")
    }

    /// An album is still looked up while the radio is stopped, a station is clicked or something else begins to play. The
    /// album came seconds later and took its place.
    func testTheLastWishCountsWhileAnAlbumIsLookedUp() async throws {
        let found = MacRobot.songs(2)
        let player = state!
        let station = InternetRadioStation(name: "Nowhere", streamURL: "https://radio.invalid/stream")
        player.playInternetRadioStation(station)
        var songs = await player.songsUnlessStopped { await player.handleStop(); return found }
        XCTAssertEqual(songs, [], "Stop ended the radio")
        player.playInternetRadioStation(station)
        songs = await player.songsUnlessStopped { player.answerPress(.stop); return found }
        XCTAssertEqual(songs, [], "Stop with the key ended the radio")
        songs = await player.songsUnlessStopped { player.playInternetRadioStation(station); return found }
        XCTAssertEqual(songs, [], "A station")

        songs = await player.songsUnlessStopped {
            // The page of the outdated wish has nothing to play and says so to the player.
            let second = await player.songsUnlessStopped { await player.playTracks([]); return found }
            XCTAssertEqual(second, found)
            return found
        }
        XCTAssertEqual(songs, [], "Another album")
        try await addSilentRows(3)
        let others = self.songs
        songs = await player.songsUnlessStopped { await player.playTracks(others); return found }
        XCTAssertEqual(songs, [], "Songs that need no search")
    }

    /// In a large library the order of the list is looked up when one of its songs is double-clicked. Stop was forgotten there.
    func testStopWhileASongOfALargeLibraryIsLookedUpStays() async throws {
        let player = state!
        player.virtualizationThreshold = 2
        try await addSilentRows(4)
        XCTAssertTrue(player.isVirtualizedLibraryMode)
        let song = songs[0]
        for isTable in [true, false] {
            let before = player.playWishCount
            let starting = Task {
                if isTable {
                    await player.playTrackFromVirtualizedTable(id: song.id, sort: TrackSortSpec(), query: "", sourceID: nil)
                } else {
                    await player.playTrack(song, inContext: [])
                }
            }
            await yieldUntil { player.playWishCount != before }
            player.stopPlayback()
            await starting.value
            XCTAssertEqual(player.queueManager.queue, [], isTable ? "The table" : "Another list")
        }
    }

    /// Play on a remote control while a song was still opening made it start paused.
    func testPlayFromARemoteWhileASongOpensDoesNotPauseIt() async throws {
        try await addSongsThatOpenSlowly(1)
        let playing = Task { await state.playTracks(songs) }
        await eventually { self.state.playbackStatus == .loading }
        guard state.playbackEngine.status == .loading else { throw XCTSkip("Opening the pipe did not wait") }
        state.answerPress(.play)
        XCTAssertFalse(state.playbackEngine.isPauseRequestedWhileLoading)
        state.answerPress(.pause)
        XCTAssertTrue(state.playbackEngine.isPauseRequestedWhileLoading)
        state.answerPress(.play)
        XCTAssertFalse(state.playbackEngine.isPauseRequestedWhileLoading)
        letOpen(songs[0])
        await playing.value
    }

    /// While a song was still opening, the player showed the place and length of the one before beside its name.
    func testTheSeekBarBelongsToTheSongThatOpens() async throws {
        try await addSongsThatOpenSlowly(2)
        songs[1].durationSeconds = 200
        try await state.database.upsertTracks(songs)
        await state.reloadTracksFromDatabase()
        state.queueManager.replaceQueue(songs.map(\.id), startAt: 1)
        state.syncQueueSnapshot()
        // Not a pipe: its waveform would keep one thread more.
        var before = songs[0]
        before.filePath = "/nowhere/before.flac"
        state.currentTrack = before
        state.playbackProgress.currentTimeSeconds = 90
        state.playbackProgress.durationSeconds = 100
        let starting = Task { await state.startPlaybackOfCurrentQueueTrack() }
        await eventually { self.state.playbackStatus == .loading }
        guard state.playbackEngine.status == .loading else { throw XCTSkip("Opening the pipe did not wait") }
        XCTAssertEqual(state.currentTrack?.id, songs[1].id)
        XCTAssertEqual(state.currentTimeSeconds, 0, accuracy: 0.1)
        XCTAssertEqual(state.durationSeconds, 200, accuracy: 0.1)
        state.seek(to: 50)
        XCTAssertEqual(state.currentTimeSeconds, 50, accuracy: 0.1, "The seek bar stays where it was put")
        letOpen(songs[1])
        _ = await starting.value
    }

    @MainActor private final class Done {
        var starting = false, next = false
    }

    /// Another output opens the song again. Next in that moment did not count the skip of a song that was heard.
    func testNextWhileAHeardSongOpensAgainIsASkip() async throws {
        try await addSongsThatOpenSlowly(2)
        for index in songs.indices { songs[index].durationSeconds = 200 }
        try await state.database.upsertTracks(songs)
        await state.reloadTracksFromDatabase()
        state.queueManager.replaceQueue(songs.map(\.id), startAt: 0)
        state.syncQueueSnapshot()
        let done = Done()
        Task { @MainActor in
            _ = await state.startPlaybackOfCurrentQueueTrack()
            done.starting = true
        }
        await eventually { self.state.playbackEngine.status == .loading }
        guard state.playbackEngine.status == .loading else { throw XCTSkip("Opening the pipe did not wait") }
        state.accumulatedListenSeconds = 40
        state.playbackProgress.currentTimeSeconds = 40
        Task { @MainActor in
            await state.nextTrack()
            done.next = true
        }
        // By a timer: every reader of the two songs keeps a thread, and on a small machine nothing that is awaited comes back then.
        for song in songs { DispatchQueue.main.asyncAfter(deadline: .now() + 1) { MainActor.assumeIsolated { self.letOpen(song) } } }
        await eventually { self.state.queueManager.currentIndex == 1 }
        let isOver = await eventually(within: 15) { done.starting && done.next }
        XCTAssertTrue(isOver, "started \(done.starting), went on \(done.next)")
        let stored = try await state.database.fetchTrack(id: songs[0].id)
        XCTAssertEqual(stored?.skipCount, 1)
    }

    /// A restored song waits at its beginning. The slider then opened the song that had played before it.
    func testTheSliderOfAWaitingSongMeansThatSong() async throws {
        try await addSilentRows(2)
        songs[1].durationSeconds = 200
        try await state.database.upsertTracks(songs)
        state.playbackEngine.setCurrentTrackForTesting(songs[0], durationSeconds: 100)
        let session = SavedQueue(name: "Evening", trackIDs: songs.map(\.id), currentIndex: 1, currentPositionSeconds: 0)
        try await state.database.upsertSavedQueue(session)
        await state.restoreListeningSession(id: session.id, autoPlay: false)
        state.seek(to: 50)
        await pause(0.3)
        XCTAssertEqual(state.playbackEngine.status, .stopped)
        XCTAssertEqual(state.currentTrack?.id, songs[1].id)
        XCTAssertEqual(state.currentTimeSeconds, 50, accuracy: 0.1)
    }

    /// The new output could not be opened: the music stopped without a word and began again at 0:00.
    func testASongThatCannotGoOnWaitsAtItsPlace() async throws {
        try await addSilentRows(2)
        songs[1].durationSeconds = 200
        try await state.database.upsertTracks(songs)
        state.queueManager.replaceQueue(songs.map(\.id), startAt: 1)
        state.syncQueueSnapshot()
        state.currentTrack = songs[1]
        state.playbackEngine.onRestartFailed?(songs[1], 42, CocoaError(.fileReadUnknown))
        XCTAssertEqual(state.currentTimeSeconds, 42, accuracy: 0.1)
        XCTAssertEqual(state.toast?.isError, true)
        await pause(0.2)
        XCTAssertEqual(state.currentTimeSeconds, 42, accuracy: 0.1)
    }

    /// Home names a song and offers to resume it. After the last song of the queue the button played the first song of the library.
    func testResumeOnHomePlaysTheSongItNamesAfterTheQueueEnded() async throws {
        try await addSilentRows(3)
        state.queueManager.replaceQueue([songs[2].id], startAt: 0)
        state.syncQueueSnapshot()
        state.currentTrack = songs[2]
        await state.handleTrackDidFinish(songs[2])
        state.togglePlayPause(ofShown: songs[2], inContext: [songs[2]])
        await pause(0.4)
        XCTAssertEqual(state.queueManager.queue, [songs[2].id])
        XCTAssertEqual(state.currentTrack?.id, songs[2].id)
    }

    /// An album was heard to its end. Space on it played the first song of the library or the one selected in a list.
    func testSpaceOnAnAlbumThatHasEndedBeginsItAgain() async throws {
        try await addSilentRows(3)
        state.queueManager.replaceQueue([songs[1].id, songs[2].id], startAt: 1)
        state.syncQueueSnapshot()
        state.currentTrack = songs[2]
        await state.handleTrackDidFinish(songs[2])
        XCTAssertFalse(state.togglesPlayPauseOfLoadedAlbum(), "The page plays the album")
        await pause(0.2)
        XCTAssertEqual(state.queueManager.queue, [songs[1].id, songs[2].id], "No other song was started")
    }

    func testSpaceOnAnAlbumThatWasStoppedGoesOnWithIt() async throws {
        try await addSilentRows(3)
        state.queueManager.replaceQueue([songs[1].id, songs[2].id], startAt: 0)
        state.syncQueueSnapshot()
        state.currentTrack = songs[1]
        state.selectedTrackIDs = [songs[0].id]
        XCTAssertTrue(state.togglesPlayPauseOfLoadedAlbum())
        await pause(0.4)
        XCTAssertEqual(state.queueManager.queue, [songs[1].id, songs[2].id])
    }

    /// With another song selected in a list, the same button played that one.
    func testResumeOnHomePlaysTheSongItNamesWhateverIsSelected() async throws {
        try await addSilentRows(3)
        state.queueManager.replaceQueue(songs.map(\.id), startAt: 1)
        state.syncQueueSnapshot()
        state.currentTrack = songs[1]
        state.selectedTrackIDs = [songs[0].id]
        XCTAssertTrue(state.selectionChangedSinceStop)
        state.togglePlayPause(ofShown: songs[1], inContext: [songs[1]])
        await pause(0.4)
        XCTAssertEqual(state.queueManager.queue, songs.map(\.id))
        XCTAssertEqual(state.queueManager.currentIndex, 1)
        XCTAssertEqual(state.currentTrack?.id, songs[1].id)
    }

    /// The playlists kept the removed songs in memory, and the next song added wrote them back into the database.
    func testRemovingAMusicFolderEmptiesThePlaylistsToo() async throws {
        try await addSilentRows(2)
        let source = LibrarySource(name: "Drive", rootPath: "/Volumes/Walk/Music")
        try await state.database.upsertSource(source)
        state.sources = try await state.database.fetchSources()
        let going = Track(sourceID: source.id, filePath: "/Volumes/Walk/Music/1.flac", title: "Going")
        try await state.database.upsertTracks([going])
        await state.reloadTracksFromDatabase()
        await state.createManualPlaylist(name: "Mix", trackIDs: [going.id, songs[0].id])
        let playlist = try XCTUnwrap(state.manualPlaylists.first { $0.name == "Mix" })
        await state.removeSource(source, deleteTracks: true)
        XCTAssertEqual(state.manualPlaylists.first { $0.id == playlist.id }?.trackIDs, [songs[0].id])
        await state.addTracks([songs[1].id], toManualPlaylist: playlist.id)
        let saved = try await state.database.fetchManualPlaylists().first { $0.id == playlist.id }
        XCTAssertEqual(saved?.trackIDs, [songs[0].id, songs[1].id])
    }

    // MARK: With real sound

    func testARestoredSessionWaitsAtItsPlace() async throws {
        try await addRealSongs(seconds: [20, 20])
        let session = SavedQueue(name: "Evening", trackIDs: songs.map(\.id), currentIndex: 1, currentPositionSeconds: 12)
        try await state.database.upsertSavedQueue(session)
        await state.restoreListeningSession(id: session.id, autoPlay: false)
        await pause(0.3)
        XCTAssertEqual(state.currentTimeSeconds, 12, accuracy: 0.1, "The window shows the place")
        state.togglePlayPause()
        await eventually { self.state.playbackEngine.status == .playing }
        XCTAssertEqual(state.playbackEngine.currentTrack?.id, songs[1].id)
        XCTAssertEqual(state.playbackEngine.liveCurrentTimeSeconds, 12, accuracy: 2, "Play goes on there")
    }

    func testAPausedQueueComesBackAtItsPlace() async throws {
        try await addRealSongs(seconds: [20, 20, 20])
        await state.playTracks([songs[0], songs[1]])
        await eventually { self.state.playbackEngine.status == .playing }
        state.seek(to: 11)
        await eventually { self.state.playbackEngine.liveCurrentTimeSeconds >= 11 }
        state.togglePlayPause()
        await eventually { self.state.playbackStatus == .paused && self.state.currentTimeSeconds >= 11 }
        await state.playTracks([songs[2]])
        await state.undoLastQueueReplacement()
        await pause(0.3)
        XCTAssertEqual(state.currentTrack?.id, songs[0].id)
        XCTAssertEqual(state.currentTimeSeconds, 11, accuracy: 2)
        state.togglePlayPause()
        await eventually { self.state.playbackEngine.status == .playing }
        XCTAssertEqual(state.playbackEngine.currentTrack?.id, songs[0].id)
        XCTAssertEqual(state.playbackEngine.liveCurrentTimeSeconds, 11, accuracy: 3)
    }

    /// The next song is buffered seconds ahead. It must not be heard after the queue was cleared.
    func testNothingFollowsAClearedQueue() async throws {
        try await addRealSongs(seconds: [3, 20])
        await state.playTracks(songs)
        await eventually { self.state.playbackEngine.liveCurrentTimeSeconds > 1 }
        state.clearQueue()
        var played: Set<UUID> = []
        await eventually {
            if let id = self.state.playbackEngine.currentTrack?.id { played.insert(id) }
            return self.state.playbackEngine.status == .stopped
        }
        XCTAssertEqual(state.playbackEngine.status, .stopped)
        XCTAssertFalse(played.contains(songs[1].id))
    }

    /// The buffered song and the playing one are removed in the last second: the one after them follows.
    func testARemovedBufferedSongDoesNotPlayOn() async throws {
        try await addRealSongs(seconds: [3, 20, 20])
        await state.playTracks(songs)
        await eventually { self.state.playbackEngine.liveCurrentTimeSeconds > 2 }
        state.removeQueueItem(at: 0)
        state.removeQueueItem(at: 0)
        await eventually { self.state.currentTrack?.id == self.songs[2].id }
        await pause(0.5)
        XCTAssertEqual(state.currentTrack?.id, songs[2].id)
        XCTAssertEqual(state.playbackEngine.currentTrack?.id, songs[2].id, "The queue and the music must agree")
    }

    /// The next sample began by itself a few seconds after Pause.
    func testPauseHoldsTheNeedleDrop() async throws {
        try await addRealSongs(seconds: [40, 40, 40])
        await state.playTracks(songs)
        await eventually { self.state.playbackStatus == .playing }
        await state.startNeedleDrop(secondsPerTrack: 1)
        await eventually { self.state.currentTrack?.id == self.songs[1].id && self.state.playbackEngine.status == .playing }
        state.togglePlayPause()
        XCTAssertEqual(state.playbackEngine.status, .paused)
        let song = state.currentTrack?.id
        await pause(2.5)
        XCTAssertEqual(state.playbackEngine.status, .paused)
        XCTAssertEqual(state.currentTrack?.id, song)
        XCTAssertTrue(state.isNeedleDropActive)
        state.stopPlayback()
        XCTAssertFalse(state.isNeedleDropActive)
        // After Stop it begins at once, in the middle of the song.
        await state.startNeedleDrop(secondsPerTrack: 60)
        XCTAssertEqual(state.playbackEngine.status, .playing)
        await eventually { self.state.playbackEngine.liveCurrentTimeSeconds >= 9 }
        XCTAssertEqual(state.playbackEngine.liveCurrentTimeSeconds, 10, accuracy: 4)
        state.stopNeedleDrop()
    }

    /// A few seconds later the next sample took the place of the station, or of the song that was clicked.
    func testAStationOrASongThatIsClickedEndsTheNeedleDrop() async throws {
        try await addSilentRows(4)
        state.queueManager.replaceQueue(songs.map(\.id), startAt: 0)
        state.syncQueueSnapshot()
        state.currentTrack = songs[0]
        await state.startNeedleDrop(secondsPerTrack: 60)
        XCTAssertTrue(state.isNeedleDropActive)
        state.playInternetRadioStation(InternetRadioStation(name: "Nowhere", streamURL: "https://radio.invalid/stream"))
        XCTAssertFalse(state.isNeedleDropActive)
        state.internetRadioPlayer.stop()

        await state.startNeedleDrop(secondsPerTrack: 60)
        XCTAssertTrue(state.isNeedleDropActive)
        await state.playTracks([songs[3]])
        XCTAssertFalse(state.isNeedleDropActive)

        await state.startNeedleDrop(secondsPerTrack: 60)
        XCTAssertTrue(state.isNeedleDropActive)
        await state.jumpToQueueIndex(0)
        XCTAssertFalse(state.isNeedleDropActive)

        await state.startNeedleDrop(secondsPerTrack: 60)
        XCTAssertTrue(state.isNeedleDropActive)
        state.startABXBlindSession()
        XCTAssertFalse(state.isNeedleDropActive, "The next sample would end the blind test")
        state.endABXBlindSession()
    }

    /// A station clicked while a song is still opening is the last thing that was asked for.
    func testAStationClickedWhileASongOpensStaysOn() async throws {
        try await addRealSongs(seconds: [20])
        let playing = Task { await state.playTracks(songs) }
        // Never without an end: a song that cannot be opened goes back to "stopped".
        let deadline = Date().addingTimeInterval(timeLimit(10))
        while state.playbackEngine.status == .stopped, Date() < deadline { await Task.yield() }
        state.playInternetRadioStation(InternetRadioStation(name: "Nowhere", streamURL: "https://radio.invalid/stream"))
        await playing.value
        await pause(0.3)
        XCTAssertEqual(state.playbackEngine.status, .paused)
        // This station cannot be reached and may have given up by itself. Switched off by the song, it says no error.
        let radio = state.internetRadioPlayer
        XCTAssertTrue(radio.activeStation != nil || radio.lastError != nil)
    }

    /// ReplayGain in the mode Auto was the same as Album on the Mac: nothing told the player which songs stand alone.
    func testSongsBesideOthersOfTheirAlbumKeepItsLevelAndOthersTheirOwn() async throws {
        songs = MacRobot.songs(5)
        for (index, album) in ["One", "One", "Two", "Three", "Three"].enumerated() { songs[index].album = album }
        try await state.database.upsertTracks(songs)
        await state.reloadTracksFromDatabase()
        state.queueManager.replaceQueue(songs.map(\.id), startAt: 0)
        state.syncQueueSnapshot()
        XCTAssertEqual((0..<5).map { state.playsInAlbum(at: $0) }, [true, true, false, true, true])

        // The player is told, for the song that starts and for the one after it.
        try await addRealSongs(seconds: [3, 20])
        await state.playTracks(songs)
        XCTAssertFalse(state.playbackEngine.isSequentialAlbumPlayback)
        songs[1].album = songs[0].album
        try await state.database.upsertTracks(songs)
        await state.reloadTracksFromDatabase()
        await state.playTracks(songs)
        XCTAssertTrue(state.playbackEngine.isSequentialAlbumPlayback)
        await eventually { self.state.currentTrack?.id == self.songs[1].id }
        XCTAssertTrue(state.playbackEngine.isSequentialAlbumPlayback)
    }

    /// The Listening Flight and the excerpts of the music pages were heard together with the station.
    func testTheRadioAndAnExcerptAreNotHeardTogether() async throws {
        let station = InternetRadioStation(name: "Nowhere", streamURL: "https://radio.invalid/stream")
        state.playInternetRadioStation(station)
        XCTAssertTrue(state.internetRadioPlayer.isOn)
        var hasEnded = false
        let token = try await state.privateListen.acquire(state, owner: UUID()) { hasEnded = true }
        XCTAssertNil(state.internetRadioPlayer.activeStation)
        await pause(0.2)
        XCTAssertFalse(hasEnded)
        // The station cannot be reached and may give up before anybody looks.
        for _ in 0..<10 where !hasEnded {
            state.playInternetRadioStation(station)
            await eventually(within: 1) { hasEnded || !self.state.internetRadioPlayer.isOn }
        }
        XCTAssertTrue(hasEnded, "The station takes over")
        state.privateListen.finish(token)
    }

    /// After a click on the mini player Space only beeped.
    func testSpaceInTheMiniPlayer() throws {
        let mini = FloatingMiniPlayerController(appState: state)
        mini.show()
        defer { mini.close() }
        let panel = try XCTUnwrap(mini.panelForTesting)
        state.playInternetRadioStation(InternetRadioStation(name: "Nowhere", streamURL: "https://radio.invalid/stream"))
        XCTAssertNotNil(state.internetRadioPlayer.activeStation)
        let space = try XCTUnwrap(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: panel.windowNumber, context: nil,
            characters: " ", charactersIgnoringModifiers: " ", isARepeat: false, keyCode: 49
        ))
        panel.keyDown(with: space)
        XCTAssertNil(state.internetRadioPlayer.activeStation, "Space ends the radio, as in the window")
    }

    /// The message only stood on the page of the stations. Elsewhere the music stopped without a word.
    func testAStationThatIsGoneSaysSoOnEveryPage() async throws {
        state.destination = .allTracks
        state.playInternetRadioStation(InternetRadioStation(name: "Nowhere", streamURL: "https://radio.invalid/stream"))
        state.internetRadioPlayer.handleStreamFailure("Gone")
        await eventually(within: 3) { self.state.toast?.isError == true }
        XCTAssertEqual(state.toast?.detail?.contains("Gone"), true)
        state.toast = nil
        state.destination = .radio
        state.radioWorkspaceMode = .liveRadio
        state.playInternetRadioStation(InternetRadioStation(name: "Nowhere", streamURL: "https://radio.invalid/stream"))
        state.internetRadioPlayer.handleStreamFailure("Gone again")
        await pause(0.3)
        XCTAssertNil(state.toast, "The page says it itself")
    }

    /// Only the bookmarks of the song that was paused for the radio did nothing: it moved unheard behind the station.
    func testABookmarkOfTheSongPausedForTheRadioIsHeard() async throws {
        try await addRealSongs(seconds: [40])
        await state.playTracks(songs)
        await eventually { self.state.playbackStatus == .playing }
        state.playInternetRadioStation(InternetRadioStation(name: "Nowhere", streamURL: "https://radio.invalid/stream"))
        await eventually { self.state.playbackStatus == .paused }
        XCTAssertEqual(state.playbackStatus, .paused)
        // The station cannot be reached and may have given up by itself.
        if !state.internetRadioPlayer.isOn {
            state.playInternetRadioStation(InternetRadioStation(name: "Nowhere", streamURL: "https://radio.invalid/stream"))
        }
        await state.jumpToBookmark(TrackBookmark(trackID: songs[0].id, trackPath: songs[0].filePath, positionSeconds: 20, name: "Solo"))
        XCTAssertFalse(state.internetRadioPlayer.isOn)
        await eventually { self.state.playbackEngine.status == .playing }
        XCTAssertEqual(state.playbackEngine.status, .playing)
        XCTAssertEqual(state.playbackEngine.liveCurrentTimeSeconds, 20, accuracy: 4)
    }

    /// The rows of the lists come without their lyrics. The lyrics page of the theater, the gatefold and the remote control
    /// said that a song has none.
    func testLyricsOfAPlayingSongFromAListAreShown() async throws {
        songs = MacRobot.songs(2)
        songs[0].lyricsSyncedLRC = "[00:01.00]One\n[00:02.00]Two"
        songs[0].hasLyricsFlag = true
        try await state.database.upsertTracks(songs)
        await state.reloadTracksFromDatabase()
        state.currentTrack = state.tracksByID[songs[0].id]
        XCTAssertNil(state.currentTrack?.lyricsSyncedLRC, "Then this test shows nothing")
        XCTAssertEqual(state.currentTrack?.hasLyrics, true)
        let shown = await state.lyricsOfShownSong()
        XCTAssertEqual(shown.syncedLRC, songs[0].lyricsSyncedLRC)
        XCTAssertEqual(MacRemoteControlCoordinator.snapshot(from: state).lyricsSyncedLRC, songs[0].lyricsSyncedLRC)
        state.nudgeLyricsSyncOffset(byMilliseconds: 100)
        XCTAssertEqual(MacRemoteControlCoordinator.snapshot(from: state).lyricsSyncedLRC, "[00:01.00]One\n[00:02.00]Two\n[offset:100]")
        state.resetLyricsSyncOffset()

        state.currentTrack = state.tracksByID[songs[1].id]
        // The remote does not wait for them. It has them when it asks again.
        XCTAssertNil(MacRemoteControlCoordinator.snapshot(from: state).lyricsSyncedLRC)
        _ = await state.lyricsOfShownSong()
        state.currentTrack = state.tracksByID[songs[0].id]
        XCTAssertNil(MacRemoteControlCoordinator.snapshot(from: state).lyricsSyncedLRC)
        await eventually { MacRemoteControlCoordinator.snapshot(from: self.state).lyricsSyncedLRC != nil }
        XCTAssertEqual(MacRemoteControlCoordinator.snapshot(from: state).lyricsSyncedLRC, songs[0].lyricsSyncedLRC)
    }

    /// The remote on the phone and in the browser showed the song that was paused for the radio, with a Play button that
    /// ended the radio.
    func testRemoteControlsShowTheStationThatIsHeard() async throws {
        try await addRealSongs(seconds: [20])
        await state.playTracks(songs)
        await eventually { self.state.playbackEngine.status == .playing }
        XCTAssertEqual(MacRemoteControlCoordinator.snapshot(from: state).trackID, songs[0].id)
        let radio = state.internetRadioPlayer
        state.playInternetRadioStation(InternetRadioStation(name: "Nowhere", streamURL: "https://radio.invalid/stream"))
        XCTAssertNotNil(radio.activeStation)
        let shown = MacRemoteControlCoordinator.snapshot(from: state), link = state.makeStudioLinkMeterPayload()
        XCTAssertNil(shown.trackID)
        XCTAssertNil(shown.artworkHash)
        XCTAssertEqual([shown.title, link.trackTitle], ["Nowhere", "Nowhere"])
        XCTAssertEqual([shown.isPlaying, link.isPlaying], [true, true])
        XCTAssertEqual([shown.durationSeconds, link.durationSeconds], [0, 0])

        radio.stop()
        XCTAssertEqual(MacRemoteControlCoordinator.snapshot(from: state).trackID, songs[0].id)
        XCTAssertEqual(state.makeStudioLinkMeterPayload().trackTitle, songs[0].displayTitle)
    }

    /// The phone's switch can be older than a change made on the Mac. "Bypass" then turned the equalizer on.
    func testTheEQSwitchOfThePhoneGetsWhatItAsksFor() async {
        state.setEqualizerMasterEnabled(true)
        let steps: [(asked: Double?, isEnabled: Bool)] = [(1, false), (1, false), (0, true), (0, true), (nil, false), (nil, true)]
        for step in steps {
            let answer = await state.applyStudioLinkControlCommand(
                StudioLinkControlCommand(action: .toggleEQBypass, doubleValue: step.asked))
            XCTAssertEqual(answer.controlAck?.accepted, true)
            XCTAssertEqual(answer.isEQBypassed, !step.isEnabled)
            XCTAssertEqual(state.playbackEngine.equalizer.isEnabled, step.isEnabled)
        }
    }

    /// The player went empty, but the music of the removed folder played on.
    func testRemovingAMusicFolderStopsItsSong() async throws {
        try await addRealSongs(seconds: [20])
        let source = LibrarySource(name: "Songs", rootPath: folder.path)
        try await state.database.upsertSource(source)
        state.sources = try await state.database.fetchSources()
        songs[0].sourceID = source.id
        try await state.database.upsertTracks(songs)
        await state.reloadTracksFromDatabase()
        await state.playTracks(songs)
        await eventually { self.state.playbackEngine.status == .playing }
        XCTAssertEqual(state.playbackEngine.status, .playing)
        await state.removeSource(source, deleteTracks: true)
        XCTAssertEqual(state.playbackEngine.status, .stopped)
        XCTAssertNil(state.currentTrack)
        XCTAssertTrue(state.queueManager.queue.isEmpty)
    }

    /// Nothing comes before the first song, so Previous begins it again, also in its first three seconds.
    func testPreviousInTheFirstSongBeginsItAgain() async throws {
        try await addRealSongs(seconds: [20])
        await state.playTracks(songs)
        await eventually { self.state.currentTimeSeconds > 1.5 }
        try XCTSkipIf(state.currentTimeSeconds > 2.5, "This machine is too slow for the first three seconds")
        await state.previousTrack()
        let isAtTheBeginning = await eventually(within: 1) { self.state.playbackEngine.liveCurrentTimeSeconds < 1 }
        XCTAssertTrue(isAtTheBeginning)
        XCTAssertEqual(state.playbackEngine.currentTrack?.id, songs[0].id)
    }
}

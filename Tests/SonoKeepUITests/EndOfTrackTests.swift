import XCTest
import SonoKeepTestSupport
@testable import SonoKeepAudio
@testable import SonoKeepCore
@testable import SonoKeepUI

/// Plays short silent songs for real and checks what happens when one of them ends.
@MainActor
final class EndOfTrackTests: XCTestCase {

    private var state: AppState!

    override func setUp() async throws {
        try await super.setUp()
        try XCTSkipIf(CoreAudioDeviceManager().defaultOutputDevice() == nil, "Needs an audio output")
    }

    override func tearDown() async throws {
        state?.playbackEngine.stop()
        state = nil
        try await super.tearDown()
    }

    /// Puts songs of the given lengths into a queue and starts the first.
    private func play(seconds: [Double]) async throws -> [Track] {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("SonoKeepEndOfTrack-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        state = AppState(
            appDataDirectory: dir, inMemory: true, launchOverrides: LaunchOverrides(suppressOnboarding: true)
        )
        await state.ensureBootstrapped()
        state.volume = 0
        var songs: [Track] = []
        for (index, length) in seconds.enumerated() {
            let url = dir.appendingPathComponent("\(index + 1).wav")
            try TestFixtures.writeSilentWAV(to: url, durationSeconds: length)
            songs.append(Track(
                filePath: url.path, format: .wav, sampleRate: 44_100, bitDepth: 16, channels: 2,
                durationSeconds: length, isLossless: true, title: "Song \(index + 1)", artists: ["Artist"],
                album: "Album \(index + 1)", albumArtists: ["Artist"], trackNumber: 1
            ))
        }
        try await state.database.upsertTracks(songs)
        await state.playTrack(songs[0], inContext: songs)
        await eventually { self.state.playbackEngine.status == .playing }
        XCTAssertEqual(state.playbackEngine.status, .playing)
        XCTAssertEqual(state.playbackEngine.currentTrack?.id, songs[0].id)
        return songs
    }

    private func pause(_ seconds: Double) async {
        try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
    }

    func testTheNextSongFollows() async throws {
        let songs = try await play(seconds: [1, 20])
        await eventually { self.state.currentTrack?.id == songs[1].id && self.state.playbackEngine.status == .playing }
        XCTAssertEqual(state.currentTrack?.id, songs[1].id)
        XCTAssertEqual(state.queueManager.currentTrackID, songs[1].id)
        XCTAssertEqual(state.playbackEngine.status, .playing)
    }

    func testSleepAtTheEndOfTheTrackStopsTheMusic() async throws {
        let songs = try await play(seconds: [2, 20])
        state.playbackEngine.setSleepTimerEndOfTrack()
        await eventually { self.state.playbackEngine.status == .stopped }
        await pause(1)
        XCTAssertEqual(state.playbackEngine.status, .stopped, "Nothing may start after the sleep timer has stopped the music")
        XCTAssertEqual(state.currentTrack?.id, songs[0].id)
        XCTAssertEqual(state.playbackEngine.sleepTimer.mode, .off)
    }

    func testSleepAtTheEndOfTheAlbumStopsTheMusic() async throws {
        let songs = try await play(seconds: [2, 20])
        state.playbackEngine.setSleepTimerEndOfAlbum()
        await eventually { self.state.playbackEngine.status == .stopped }
        await pause(1)
        XCTAssertEqual(state.playbackEngine.status, .stopped)
        XCTAssertEqual(state.currentTrack?.id, songs[0].id)
    }

    /// The next song is buffered about two seconds ahead.
    func testStopAfterThisSongWorksInItsLastSecond() async throws {
        let songs = try await play(seconds: [3, 20])
        await eventually { self.state.playbackEngine.liveCurrentTimeSeconds > 2 }
        state.stopAfterCurrent = true
        var played: Set<UUID> = []
        await eventually {
            if let id = self.state.playbackEngine.currentTrack?.id { played.insert(id) }
            return self.state.playbackEngine.status == .stopped
        }
        await pause(0.5)
        XCTAssertEqual(state.playbackEngine.status, .stopped)
        XCTAssertFalse(played.contains(songs[1].id))
        XCTAssertFalse(state.stopAfterCurrent, "It applies once")
    }

    func testAQueueChangedInTheLastSecondIsFollowed() async throws {
        let songs = try await play(seconds: [3, 20, 20])
        await eventually { self.state.playbackEngine.liveCurrentTimeSeconds > 2 }
        state.moveQueueItems(from: IndexSet(integer: 2), to: 1)
        await eventually { self.state.currentTrack?.id != songs[0].id }
        await pause(0.7)
        XCTAssertEqual(state.currentTrack?.id, songs[2].id)
        XCTAssertEqual(state.playbackEngine.currentTrack?.id, songs[2].id, "The queue and the music must agree")
        XCTAssertEqual(state.queueManager.currentTrackID, songs[2].id)
    }

    func testAFadeOutDoesNotStopTheSongStartedAfterIt() async throws {
        let songs = try await play(seconds: [20, 20])
        state.fadeOutAndStop(seconds: 1)
        await pause(0.3)
        await state.playTrack(songs[1], inContext: songs)
        await pause(1.2)
        XCTAssertEqual(state.playbackEngine.status, .playing)
        XCTAssertEqual(state.currentTrack?.id, songs[1].id)
    }

    func testAFadeOutPausedAndResumedDoesNotStopTheMusic() async throws {
        _ = try await play(seconds: [20])
        state.fadeOutAndStop(seconds: 1)
        await pause(0.2)
        state.togglePlayPause()
        await eventually { self.state.playbackEngine.status == .paused }
        await pause(0.2)
        state.togglePlayPause()
        // On a busy Mac the output needs a moment to start again.
        await eventually { self.state.playbackEngine.status == .playing }
        await pause(1.2)
        XCTAssertEqual(state.playbackEngine.status, .playing)
    }

    func testAFadeOutReachingTheEndOfTheSongStops() async throws {
        let songs = try await play(seconds: [2, 20])
        // Songs that do not follow on without a gap, such as ones with another sample rate.
        state.playbackEngine.preloadNext(track: nil)
        state.fadeOutAndStop(seconds: 6)
        await eventually { self.state.playbackEngine.status == .stopped }
        await pause(0.7)
        XCTAssertEqual(state.playbackEngine.status, .stopped)
        XCTAssertEqual(state.currentTrack?.id, songs[0].id)
    }

    /// A drive that disappears ends the song like its real end. The place in a long recording has to survive that.
    func testALongRecordingKeepsItsPlaceWhenItsFileCannotBeRead() async throws {
        let songs = try await play(seconds: [80])
        state.preferences.resumeThresholdMinutes = 1
        let song = songs[0]
        func saved() async throws -> Double? { try await state.database.fetchTrack(id: song.id)?.resumePositionSeconds }

        state.seek(to: 30)
        await eventually { self.state.playbackEngine.liveCurrentTimeSeconds >= 30 }
        state.playbackEngine.onReadError?(song, CocoaError(.fileReadCorruptFile))
        await pause(0.1)
        state.playbackEngine.stop()
        await state.handleTrackDidFinish(song)
        await pause(0.3)
        let kept = try await saved()
        XCTAssertEqual(kept ?? 0, 30, accuracy: 3)

        // The real end still forgets it.
        await state.handleTrackDidFinish(song)
        await pause(0.3)
        let forgotten = try await saved()
        XCTAssertNil(forgotten)
    }

    /// With the whole folder gone, the next songs cannot be played either. The music waits at the song instead of running through the queue.
    func testTheMusicWaitsAtTheSongWhenItsDriveIsGone() async throws {
        let songs = try await play(seconds: [20, 20])
        let folder = URL(fileURLWithPath: songs[0].filePath).deletingLastPathComponent()
        state.sources = [LibrarySource(name: "Drive", rootPath: folder.path, lastScanDate: Date())]
        // A drive that is gone: the folder is not at its place any more.
        let away = folder.deletingLastPathComponent().appendingPathComponent("Away-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.moveItem(at: folder, to: away)
        addTeardownBlock { try? FileManager.default.removeItem(at: away) }
        state.playbackEngine.onReadError?(songs[0], CocoaError(.fileReadCorruptFile))
        await pause(0.1)
        state.playbackEngine.stop()
        await state.handleTrackDidFinish(songs[0])
        await pause(0.5)
        XCTAssertEqual(state.playbackEngine.status, .stopped)
        XCTAssertEqual(state.currentTrack?.id, songs[0].id)
        XCTAssertEqual(state.queueManager.currentTrackID, songs[0].id)
    }

    /// The next song is handed to the player early. What was done with it since must be there when it begins.
    func testASongLovedWhileItWaitedHasItsHeartInALargeLibrary() async throws {
        let songs = try await play(seconds: [20, 20])
        state.virtualizationThreshold = 1
        await state.reloadTracksFromDatabase()
        XCTAssertTrue(state.tracksByID.isEmpty)
        await state.setTrackLoved(trackID: songs[1].id, isLoved: true)
        // As after a change without a gap: the player is in the next song already, with the copy it was given before.
        try await state.playbackEngine.play(track: songs[1])
        await state.handleTrackDidFinish(songs[0])
        XCTAssertEqual(state.currentTrack?.id, songs[1].id)
        XCTAssertEqual(state.currentTrack?.isLoved, true)
    }

    func testRepeatOneGivesUpOnASongThatCannotBeRead() async throws {
        let songs = try await play(seconds: [20])
        state.queueManager.repeatMode = .one
        for _ in 1...3 {
            state.playbackEngine.stop()
            state.playbackEngine.onReadError?(songs[0], CocoaError(.fileReadCorruptFile))
            await pause(0.05)
            await state.handleTrackDidFinish(songs[0])
        }
        XCTAssertEqual(state.playbackEngine.status, .stopped)
    }
}

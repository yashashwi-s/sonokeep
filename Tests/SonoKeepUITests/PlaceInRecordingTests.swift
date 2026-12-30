import XCTest
import SonoKeepTestSupport
@testable import SonoKeepAudio
@testable import SonoKeepCore
@testable import SonoKeepUI

/// The place in a long recording survives everything that ends the music. Plays silent files for real.
@MainActor
final class PlaceInRecordingTests: XCTestCase {

    private var state: AppState!
    private var folder: URL!

    override func setUp() async throws {
        try await super.setUp()
        try XCTSkipIf(CoreAudioDeviceManager().defaultOutputDevice() == nil, "Needs an audio output")
    }

    override func tearDown() async throws {
        state?.playbackEngine.stop()
        state = nil
        try await super.tearDown()
    }

    /// A recording of 80 seconds and a song after it. The recording plays, 30 seconds in.
    private func playRecording(largeLibrary: Bool = false) async throws -> [Track] {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("SonoKeepPlace-\(UUID().uuidString)", isDirectory: true)
        folder = dir.appendingPathComponent("Music", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        state = AppState(
            appDataDirectory: dir, inMemory: true, launchOverrides: LaunchOverrides(suppressOnboarding: true)
        )
        await state.ensureBootstrapped()
        state.volume = 0
        state.preferences.resumeThresholdMinutes = 1
        var songs: [Track] = []
        for (index, length) in [80.0, 20.0].enumerated() {
            let url = folder.appendingPathComponent("\(index + 1).wav")
            try TestFixtures.writeSilentWAV(to: url, durationSeconds: length)
            songs.append(Track(
                filePath: url.path, format: .wav, sampleRate: 44_100, bitDepth: 16, channels: 2,
                durationSeconds: length, isLossless: true, title: "Song \(index + 1)", artists: ["Artist"],
                album: "Album \(index + 1)", albumArtists: ["Artist"], trackNumber: 1
            ))
        }
        try await state.database.upsertTracks(songs)
        if largeLibrary { state.virtualizationThreshold = 1 }
        await state.reloadTracksFromDatabase()
        XCTAssertEqual(state.isVirtualizedLibraryMode, largeLibrary)
        await state.playTrack(songs[0], inContext: songs)
        await eventually { self.state.playbackStatus == .playing }
        XCTAssertEqual(state.playbackStatus, .playing)
        state.seek(to: 30)
        await eventually { self.state.playbackEngine.liveCurrentTimeSeconds >= 30 }
        return songs
    }

    private func savedPlace(of track: Track) async throws -> Double {
        try await state.database.fetchTrack(id: track.id)?.resumePositionSeconds ?? 0
    }

    private func assertGoesOn(in track: Track, file: StaticString = #filePath, line: UInt = #line) async {
        await eventually { self.state.playbackStatus == .playing && self.state.playbackEngine.currentTrack?.id == track.id }
        XCTAssertEqual(state.currentTrack?.id, track.id, file: file, line: line)
        XCTAssertEqual(state.playbackEngine.status, .playing, file: file, line: line)
        XCTAssertGreaterThan(state.playbackEngine.liveCurrentTimeSeconds, 27, "It starts from the beginning", file: file, line: line)
    }

    func testStopKeepsThePlaceAndPlayGoesOnThere() async throws {
        let songs = try await playRecording()
        // The other song is selected, which does not mean "play this one": it was selected before.
        state.selectedTrackIDs = [songs[1].id]
        state.stopPlayback()
        try await eventually { try await self.savedPlace(of: songs[0]) > 0 }
        let place = try await savedPlace(of: songs[0])
        XCTAssertEqual(place, 30, accuracy: 3)

        // Stopping once more must not store 0:00.
        state.stopPlayback()
        await state.handleStop()
        let kept = try await savedPlace(of: songs[0])
        XCTAssertEqual(kept, 30, accuracy: 3)

        await eventually { self.state.playbackStatus == .stopped }
        state.togglePlayPause()
        await assertGoesOn(in: songs[0])
    }

    func testQuitKeepsThePlace() async throws {
        let songs = try await playRecording()
        state.savePlaceBeforeQuit()
        state.playbackEngine.stop()
        let place = try await savedPlace(of: songs[0])
        XCTAssertEqual(place, 30, accuracy: 3)
    }

    /// Asleep in the middle of a long recording: the next day it began again at 0:00.
    func testTheSleepTimerKeepsThePlaceAndPlayGoesOnThere() async throws {
        let songs = try await playRecording()
        state.playbackEngine.startSleepTimer(minutes: 0.05, fadeOutSeconds: 0.5)
        await eventually(within: 20) { self.state.playbackEngine.status == .stopped && self.state.playbackStatus == .stopped }
        XCTAssertEqual(state.playbackStatus, .stopped)
        try await eventually { try await self.savedPlace(of: songs[0]) > 0 }
        let place = try await savedPlace(of: songs[0])
        XCTAssertGreaterThan(place, 27)
        XCTAssertLessThan(place, 70)
        state.togglePlayPause()
        await assertGoesOn(in: songs[0])
    }

    /// Tags were written and the file was put into its folder while it played. The player must know where it is now.
    func testThePlayerHearsOfTheNewPlaceOfTheFile() async throws {
        var song = try await playRecording()[0]
        let place = folder.appendingPathComponent("Moved.wav")
        try FileManager.default.moveItem(atPath: song.filePath, toPath: place.path)
        song.filePath = place.path
        state.applyUpsertedTracks([song])
        XCTAssertEqual(state.currentTrack?.filePath, place.path)
        XCTAssertEqual(state.playbackEngine.currentTrack?.filePath, place.path)
        XCTAssertEqual(state.playbackEngine.status, .playing)
    }

    /// The samples start elsewhere. A song clicked while they play must not make that the place of the recording.
    func testASongClickedDuringTheNeedleDropKeepsThePlace() async throws {
        let songs = try await playRecording()
        state.stopPlayback()
        try await eventually { try await self.savedPlace(of: songs[0]) > 0 }
        await eventually { self.state.playbackStatus == .stopped }
        await state.startNeedleDrop(secondsPerTrack: 60, startFraction: 0.1)
        await eventually { self.state.playbackEngine.status == .playing && self.state.playbackEngine.liveCurrentTimeSeconds >= 7 }
        await state.playTracks([songs[1]])
        XCTAssertFalse(state.isNeedleDropActive)
        try await Task.sleep(for: .milliseconds(200))
        let place = try await savedPlace(of: songs[0])
        XCTAssertEqual(place, 30, accuracy: 3)
    }

    /// The only output is gone, for example because the sound service of macOS starts again. Play began at 0:00.
    func testPlayGoesOnWhereTheLastOutputWasLost() async throws {
        let songs = try await playRecording()
        await eventually { self.state.lastObservedPlaybackTime >= 30 }
        state.playbackEngine.onOutputDeviceLostStop?("DAC")
        XCTAssertEqual(state.currentTimeSeconds, 30, accuracy: 3)
        try await eventually { try await self.savedPlace(of: songs[0]) > 0 }
        await eventually { self.state.playbackStatus == .stopped }
        XCTAssertEqual(state.currentTimeSeconds, 30, accuracy: 3)
        state.togglePlayPause()
        await assertGoesOn(in: songs[0])
    }

    /// Compare A/B and the blind test use the same engine, which forgot the recording.
    func testListeningToAComparisonKeepsThePlace() async throws {
        let songs = try await playRecording()
        await state.auditionABXTrack(songs[1])
        XCTAssertTrue(state.playbackEngine.isPrivateABXAuditionActive)
        state.endABXBlindSession()
        await eventually { self.state.playbackStatus == .stopped }
        try await eventually { try await self.savedPlace(of: songs[0]) > 0 }
        let place = try await savedPlace(of: songs[0])
        XCTAssertEqual(place, 30, accuracy: 3)
        state.togglePlayPause()
        await assertGoesOn(in: songs[0])
    }

    /// Paused with a media key, the place was only saved at Quit, and lost when the Mac went down before that.
    func testPauseWithAMediaKeySavesThePlace() async throws {
        let songs = try await playRecording()
        await state.handlePause()
        try await eventually { try await self.savedPlace(of: songs[0]) > 0 }
        let place = try await savedPlace(of: songs[0])
        XCTAssertEqual(place, 30, accuracy: 3)
    }

    func testNextAfterStopKeepsThePlace() async throws {
        let songs = try await playRecording()
        await state.handleStop()
        await eventually { self.state.playbackStatus == .stopped }
        await state.nextTrack()
        let place = try await savedPlace(of: songs[0])
        XCTAssertEqual(place, 30, accuracy: 3)
    }

    /// The drive goes away in the middle and comes back.
    func testPlayGoesOnWhereTheDriveWentAway() async throws {
        let songs = try await playRecording()
        state.sources = [LibrarySource(name: "Drive", rootPath: folder.path, lastScanDate: Date())]
        let away = folder.deletingLastPathComponent().appendingPathComponent("Away", isDirectory: true)
        try FileManager.default.moveItem(at: folder, to: away)
        state.playbackEngine.onReadError?(songs[0], CocoaError(.fileReadCorruptFile))
        try await Task.sleep(for: .milliseconds(100))
        state.playbackEngine.stop()
        await state.handleTrackDidFinish(songs[0])
        await eventually { self.state.playbackStatus == .stopped }
        XCTAssertEqual(state.playbackStatus, .stopped)

        // Too early: the drive is still away. That must not cost the place.
        state.togglePlayPause()
        try await Task.sleep(for: .milliseconds(500))
        await eventually { self.state.playbackStatus == .stopped }

        try FileManager.default.moveItem(at: away, to: folder)
        state.togglePlayPause()
        await assertGoesOn(in: songs[0])
        let place = try await savedPlace(of: songs[0])
        XCTAssertEqual(place, 30, accuracy: 3)
    }

    /// With nothing after it in the queue, Play means the same song too.
    func testPlayGoesOnInTheLastSongAfterAReadError() async throws {
        let songs = try await playRecording()
        await state.playTracks([songs[0]])
        await assertGoesOn(in: songs[0])
        state.playbackEngine.onReadError?(songs[0], CocoaError(.fileReadCorruptFile))
        try await Task.sleep(for: .milliseconds(100))
        state.playbackEngine.stop()
        await state.handleTrackDidFinish(songs[0])
        await eventually { self.state.playbackStatus == .stopped }
        state.selectedTrackIDs = []
        state.togglePlayPause()
        await assertGoesOn(in: songs[0])
    }

    /// Above 10,000 songs the pages hold copies of the songs that were read before the pause.
    func testALargeLibraryKnowsThePlaceInTheSameSession() async throws {
        let songs = try await playRecording(largeLibrary: true)
        state.togglePlayPause()
        try await eventually { try await self.savedPlace(of: songs[0]) > 0 }
        await state.playTracks([songs[1]])
        await eventually { self.state.playbackEngine.currentTrack?.id == songs[1].id }
        // The list says how much is left, though its row was read before the song was heard.
        XCTAssertEqual(state.placeInRecording(of: TrackRowSummary(track: songs[0])) ?? 0, 30, accuracy: 3)
        await state.playTracks([songs[0]])
        await assertGoesOn(in: songs[0])
    }
}

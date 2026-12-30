import XCTest
@testable import SonoKeepAudio
import SonoKeepCore
@testable import SonoKeep

/// Things that only go wrong when two parts of the player meet.
@MainActor
final class MobilePlayerCombinationsTests: XCTestCase {
    private var folder: URL!

    override func setUp() async throws {
        try await super.setUp()
        folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("SonoKeepCombinations-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: folder)
        try await super.tearDown()
    }

    private func makePlayer(database: LibraryDatabase? = nil) throws -> MobilePlaybackController {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "audio.sonokeep.tests.combinations.\(UUID().uuidString)"))
        return MobilePlaybackController(
            database: try database ?? LibraryDatabase(inMemory: true),
            engine: MobileAudioEngine(enableAudioSession: false),
            musicDirectoryURL: folder, userDefaults: defaults, enableSystemIntegration: false
        )
    }

    private func song(_ title: String, album: String = "Album") -> Track {
        Track(filePath: folder.appendingPathComponent("\(title).wav").path, format: .wav, sampleRate: 8_000,
              bitDepth: 16, channels: 1, durationSeconds: 60, title: title, artists: ["Artist"], album: album)
    }

    /// A minute of silence.
    private func writeSong(_ title: String, album: String = "Album") throws -> Track {
        let size = 60 * 16_000
        var file = Data()
        func text(_ value: String) { file.append(contentsOf: Array(value.utf8)) }
        func number<T: FixedWidthInteger>(_ value: T) {
            withUnsafeBytes(of: value.littleEndian) { file.append(contentsOf: $0) }
        }
        text("RIFF"); number(UInt32(36 + size)); text("WAVE")
        text("fmt "); number(UInt32(16)); number(UInt16(1)); number(UInt16(1))
        number(UInt32(8_000)); number(UInt32(16_000)); number(UInt16(2)); number(UInt16(16))
        text("data"); number(UInt32(size))
        file.append(Data(count: size))
        let track = song(title, album: album)
        try file.write(to: URL(fileURLWithPath: track.filePath))
        return track
    }

    private func eventually(_ condition: () -> Bool) async -> Bool {
        for _ in 0..<1_000 {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return condition()
    }

    // MARK: - Stars that can't be saved

    /// A double tap on the cover, the Lock Screen and Siri showed a heart for a song from a music server. It was kept nowhere.
    func testAHeartForASongFromAServerSaysWhyItIsNotKept() async throws {
        let database = try LibraryDatabase(inMemory: true)
        let folder = "/private/var/mobile/OpenSubsonicCache/Pinned"
        let track = Track(filePath: folder + "/song.flac", durationSeconds: 60, title: "Song", artists: ["Artist"], album: "Album")
        let player = try makePlayer(database: database)
        defer { player.stopPlayback() }
        player.enqueueLast([track])
        await player.toggleLoveCurrentTrack()
        XCTAssertFalse(player.isCurrentTrackLoved)
        XCTAssertEqual(player.queue.first?.isLoved, false)
        XCTAssertEqual(player.lastPlaybackError, String(localized: "This song plays from a server and is not in your library."))
        await player.setRatingForCurrentTrack(80)
        XCTAssertEqual(player.currentTrack?.rating, 0)
        XCTAssertEqual(player.lastPlaybackError, String(localized: "This song plays from a server and is not in your library."))
    }

    /// They stayed on the page and were gone at the next start.
    func testStarsThatCannotBeSavedAreTakenBackAndSaySo() async throws {
        let database = try LibraryDatabase(inMemory: true)
        let track = try writeSong("Rated")
        try await database.upsertTracks([track])
        let player = try makePlayer(database: database)
        defer { player.stopPlayback() }
        await player.play(tracks: [track], startingAt: 0)
        player.pausePlayback()
        player.clearPlaybackError()
        await player.setRatingForCurrentTrack(80)
        XCTAssertEqual(player.currentTrack?.rating, 80)
        XCTAssertNil(player.lastPlaybackError)

        try await database.deleteTrack(id: track.id)
        await player.setRatingForCurrentTrack(20)
        XCTAssertEqual(player.currentTrack?.rating, 80)
        XCTAssertEqual(player.queue.first?.rating, 80)
        XCTAssertNotNil(player.lastPlaybackError)
    }

    // MARK: - Measuring songs for the sound map

    func testTheSoundMapSaysWhyItWaits() {
        XCTAssertNil(SoundMapScanWait(thermalState: .fair, isLoopOn: false))
        XCTAssertEqual(SoundMapScanWait(thermalState: .serious, isLoopOn: true), .deviceIsHot)
        XCTAssertEqual(SoundMapScanWait(thermalState: .critical, isLoopOn: false), .deviceIsHot)
        XCTAssertEqual(SoundMapScanWait(thermalState: .nominal, isLoopOn: true), .loopIsOn)
    }

    // MARK: - A song that can't be played

    /// The page showed the new title over the cover, the lyrics and the marks of the song before.
    func testASongWithoutItsFileDoesNotKeepTheLyricsOfTheSongBefore() async throws {
        let first = try writeSong("First")
        let words = folder.appendingPathComponent("First.lrc")
        try "[00:01.00]Only in the first song".write(to: words, atomically: true, encoding: .utf8)
        let player = try makePlayer()
        defer { player.stopPlayback() }

        await player.play(tracks: [first, song("Gone")], startingAt: 0)
        let hasWords = await eventually { !player.parsedSyncedLyrics.isEmpty }
        XCTAssertTrue(hasWords)
        await player.nextTrack()
        XCTAssertEqual(player.currentTrack?.title, "Gone")
        XCTAssertNotNil(player.lastPlaybackError)
        XCTAssertTrue(player.parsedSyncedLyrics.isEmpty)
        XCTAssertNil(player.currentLyrics.syncedLRC)

        // The same for a kind of file that is refused, together with the passage that was marked.
        await player.previousTrack()
        XCTAssertEqual(player.currentTrack?.title, "First")
        let hasWordsAgain = await eventually { !player.parsedSyncedLyrics.isEmpty }
        XCTAssertTrue(hasWordsAgain)
        player.lyricsOffsetSeconds = 1
        player.setABLoopStart(at: 5)
        player.setABLoopEnd(at: 10)
        var refused = song("Refused")
        refused.filePath = folder.appendingPathComponent("Refused.wma").path
        refused.format = .wma
        await player.play(tracks: [refused], startingAt: 0)
        XCTAssertEqual(player.currentTrack?.title, "Refused")
        XCTAssertNotNil(player.lastPlaybackError)
        XCTAssertTrue(player.parsedSyncedLyrics.isEmpty)
        XCTAssertEqual(player.lyricsOffsetSeconds, 0)
        XCTAssertNil(player.abLoopStartSeconds)
        XCTAssertNil(player.abLoopEndSeconds)
    }

    // MARK: - Album session

    /// A session took shuffle and Repeat away before the queue was noted. A shuffled saved queue came back in its
    /// shuffled order for good, and after Undo the session went on over the old queue: shuffle could not be used.
    func testAnAlbumSessionLeavesTheSavedQueueAndUndoAsTheyWere() async throws {
        let database = try LibraryDatabase(inMemory: true)
        let queued = try ["A", "B", "C", "D"].map { try writeSong($0) }
        let album = try ["Side 1", "Side 2"].map { try writeSong($0, album: "Session") }
        try await database.upsertTracks(queued + album)
        let player = try makePlayer(database: database)
        defer { player.stopPlayback() }
        await player.play(tracks: queued, startingAt: 0)
        await player.saveCurrentQueue(named: "Evening")
        let savedID = try XCTUnwrap(player.activeSavedQueueID)
        player.crossfadeEnabled = true
        player.repeatMode = .all
        player.setShuffleMode(.tracks)
        let shuffled = player.queue.map(\.id)

        let session = player.albumSessionController
        await session.startSession(
            albumKey: "session", albumTitle: "Session", albumArtist: "Artist", tracks: album, playback: player
        )
        XCTAssertTrue(session.isSessionActive)
        XCTAssertFalse(player.isShuffleEnabled)
        XCTAssertFalse(player.crossfadeEnabled)
        XCTAssertEqual(player.repeatMode, .off)
        let kept = player.sessionState(forSavedQueue: savedID)
        XCTAssertTrue(kept.isShuffleEnabled)
        XCTAssertEqual(kept.repeatMode, .all)
        XCTAssertEqual(kept.originalPositions?.count, queued.count)

        player.undoLastQueueMutation()
        XCTAssertFalse(session.isSessionActive)
        XCTAssertEqual(player.queue.map(\.id), shuffled)
        XCTAssertEqual(player.activeSavedQueueID, savedID)
        XCTAssertEqual(player.shuffleMode, .tracks)
        XCTAssertEqual(player.repeatMode, .all)
        XCTAssertTrue(player.crossfadeEnabled)
        player.toggleShuffle()
        XCTAssertEqual(player.queue.map(\.title), ["A", "B", "C", "D"])
    }

    // MARK: - Lyrics

    /// The last line is often timed as the song ends, and Save comes when the next one plays. The old offset stayed then
    /// and moved every line that had just been timed by hand.
    func testNewLyricTimesStartWithoutTheOldOffsetWhenAnotherSongPlays() async throws {
        let timed = try writeSong("Timed"), next = try writeSong("Next")
        let player = try makePlayer()
        defer { player.stopPlayback() }
        await player.play(tracks: [timed, next], startingAt: 0)
        player.lyricsOffsetSeconds = 1.5
        await player.nextTrack()
        XCTAssertEqual(player.lyricsOffsetSeconds, 0)
        player.lyricsOffsetSeconds = 0.5
        player.resetLyricsOffset(for: timed.id)
        XCTAssertEqual(player.lyricsOffsetSeconds, 0.5, "The song that plays keeps its own")
        await player.previousTrack()
        XCTAssertEqual(player.currentTrack?.id, timed.id)
        XCTAssertEqual(player.lyricsOffsetSeconds, 0)
        player.lyricsOffsetSeconds = 2
        player.resetLyricsOffset(for: timed.id)
        XCTAssertEqual(player.lyricsOffsetSeconds, 0)
    }

    // MARK: - The last song

    /// Next is off at the last song, but a swipe over the cover still went on, which stopped the music.
    func testNothingIsLeftToSkipToAtTheLastSong() async throws {
        let player = try makePlayer()
        defer { player.stopPlayback() }
        XCTAssertFalse(player.hasSongToSkipTo)
        await player.play(tracks: [try writeSong("One"), try writeSong("Two")], startingAt: 0)
        XCTAssertTrue(player.hasSongToSkipTo)
        await player.nextTrack()
        XCTAssertFalse(player.hasSongToSkipTo)
        player.repeatMode = .all
        XCTAssertTrue(player.hasSongToSkipTo)
    }

    // MARK: - A repeating passage

    /// With a crossfade, the next song was heard over the end of the passage in every round, and a passage up to the end
    /// of the song could go on to the next song instead of back to A.
    func testNoSongFollowsWhileAPassageRepeats() async throws {
        let one = try writeSong("One", album: "First album"), two = try writeSong("Two", album: "Second album")
        let player = try makePlayer()
        defer { player.stopPlayback() }
        player.crossfadeEnabled = true
        await player.play(tracks: [one, two], startingAt: 0)
        func prepared() -> String? { player.engine.decoderStream?.preloadedNextTrack?.title }
        let isPrepared = await eventually { prepared() == "Two" }
        XCTAssertTrue(isPrepared)

        player.setABLoopStart(at: 50)
        XCTAssertEqual(prepared(), "Two", "A alone is no passage yet")
        player.setABLoopEnd(at: 59.9)
        let isHeld = await eventually { prepared() == nil }
        XCTAssertTrue(isHeld)
        await player.handleStreamCompleted()
        XCTAssertEqual(player.currentTrack?.id, one.id)
        XCTAssertEqual(player.currentQueueIndex, 0)
        XCTAssertTrue(player.isABLoopActive)
        XCTAssertGreaterThanOrEqual(player.currentTime, 50)

        player.clearABLoop()
        let isPreparedAgain = await eventually { prepared() == "Two" }
        XCTAssertTrue(isPreparedAgain)
        await player.handleStreamCompleted()
        XCTAssertEqual(player.currentTrack?.id, two.id)
    }
}

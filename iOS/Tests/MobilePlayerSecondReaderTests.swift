import XCTest
@testable import SonoKeepAudio
import SonoKeepCore
import SonoKeepMetadata
@testable import SonoKeepIntegrations
@testable import SonoKeep

/// Sends ten seconds of silence for every song.
private final class SilentMusicServer: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        guard let url = request.url,
              let response = HTTPURLResponse(
                url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "audio/wav"]
              ) else { return }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: silentWave(seconds: 10))
        client?.urlProtocolDidFinishLoading(self)
    }
}

private func silentWave(seconds: Int) -> Data {
    let size = seconds * 16_000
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
    return file
}

/// Faults a second reader found in the player.
@MainActor
final class MobilePlayerSecondReaderTests: XCTestCase {
    private var folder: URL!

    override func setUp() async throws {
        try await super.setUp()
        folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("SonoKeepSecondReader-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: folder)
        try await super.tearDown()
    }

    private func newDefaults() throws -> UserDefaults {
        try XCTUnwrap(UserDefaults(suiteName: "audio.sonokeep.tests.secondreader.\(UUID().uuidString)"))
    }

    private func makePlayer(database: LibraryDatabase? = nil) throws -> MobilePlaybackController {
        MobilePlaybackController(
            database: try database ?? LibraryDatabase(inMemory: true),
            engine: MobileAudioEngine(enableAudioSession: false),
            musicDirectoryURL: folder, userDefaults: try newDefaults(), enableSystemIntegration: false
        )
    }

    private func writeSong(_ title: String) throws -> Track {
        let file = folder.appendingPathComponent("\(title).wav")
        try silentWave(seconds: 60).write(to: file)
        return Track(filePath: file.path, format: .wav, sampleRate: 8_000, bitDepth: 16, channels: 1,
                     durationSeconds: 60, title: title, artists: ["Artist"], album: "Album")
    }

    private func eventually(_ condition: () -> Bool) async -> Bool {
        for _ in 0..<1_000 {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return condition()
    }

    // MARK: - Music servers

    /// "Download All" and the pin moved the files of the album that was playing, and the music stopped after the song.
    func testAnAlbumFromAServerPlaysOnWhileItIsPinnedAndUnpinned() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [SilentMusicServer.self]
        let store = MobileOpenSubsonicStore(
            userDefaults: try newDefaults(),
            cacheDirectory: folder.appendingPathComponent("Server", isDirectory: true),
            urlSession: URLSession(configuration: config), networkClassProvider: { .wifi }
        )
        _ = try store.addOrUpdateProfile(
            name: "Stub", serverURL: "https://music.example.local:4533", username: "listener", password: "secret"
        )
        let songs = try ["one", "two", "three"].map { id in
            let json = #"{"id":"\#(id)","title":"\#(id)","album":"Album","artist":"Artist","duration":10,"suffix":"wav"}"#
            return try JSONDecoder().decode(OpenSubsonicSong.self, from: Data(json.utf8))
        }
        let player = try makePlayer()
        defer { player.stopPlayback() }
        await store.playSongs(songs, via: player)
        let isQueued = await eventually { player.queue.count == 3 }
        XCTAssertTrue(isQueued)
        player.pausePlayback()

        func filesAreThere() -> Bool {
            let paths = player.queue.map(\.filePath) + [player.currentTrack?.filePath ?? ""]
            return paths.allSatisfy { FileManager.default.fileExists(atPath: $0) }
        }
        for song in songs { _ = try await store.pinSong(song) }
        XCTAssertTrue(player.queue.allSatisfy { $0.filePath.hasPrefix(store.pinnedCacheDirectory.path) })
        XCTAssertTrue(filesAreThere())
        // After a change of the output, the engine opens the song again from its own copy.
        XCTAssertEqual(player.engine.currentTrack?.filePath, player.currentTrack?.filePath)
        XCTAssertEqual(player.engine.decoderStream?.currentTrack.filePath, player.currentTrack?.filePath)
        await player.nextTrack()
        XCTAssertEqual(player.currentTrack?.title, "two")
        XCTAssertNil(player.lastPlaybackError)

        for song in songs { store.unpinSong(song.id) }
        XCTAssertTrue(filesAreThere())
        await player.nextTrack()
        XCTAssertEqual(player.currentTrack?.title, "three")
        XCTAssertNil(player.lastPlaybackError)
    }

    // MARK: - Lyrics

    /// Songs come from the lists without their lyrics, and the player looked only into the file. Lyrics that were typed,
    /// imported in the tag editor or synced from the Mac never showed, and cleared ones stayed.
    func testLyricsKeptInTheLibraryAreShownAndClearedOnesAreNot() async throws {
        let database = try LibraryDatabase(inMemory: true)
        var typed = try writeSong("Typed")
        typed.lyricsPlain = "Words of the library"
        var cleared = try writeSong("Cleared")
        cleared.userEditedFields = [TrackMetadataField.lyrics.rawValue]
        try "[00:01.00]Words of the file".write(
            to: folder.appendingPathComponent("Cleared.lrc"), atomically: true, encoding: .utf8
        )
        let untouched = try writeSong("Untouched")
        try "[00:01.00]Words beside it".write(
            to: folder.appendingPathComponent("Untouched.lrc"), atomically: true, encoding: .utf8
        )
        var clearedOnMac = try writeSong("Cleared on the Mac")
        clearedOnMac.hasLegacyMetadataGuard = true
        try "[00:01.00]Words of the file".write(
            to: folder.appendingPathComponent("Cleared on the Mac.lrc"), atomically: true, encoding: .utf8
        )
        let all = [typed, cleared, untouched, clearedOnMac]
        try await database.upsertTracks(all)
        let list = try await database.fetchTracks(ids: all.map(\.id))
        let songs = all.compactMap { song in list.first { $0.id == song.id } }
        XCTAssertNil(songs.first?.lyricsPlain)
        XCTAssertEqual(songs.count, 4)
        let player = try makePlayer(database: database)
        defer { player.stopPlayback() }

        await player.play(tracks: songs, startingAt: 0)
        let isShown = await eventually { player.currentLyrics.plainText == "Words of the library" }
        XCTAssertTrue(isShown)
        await player.nextTrack()
        try await Task.sleep(for: .seconds(1))
        XCTAssertEqual(player.currentTrack?.title, "Cleared")
        XCTAssertTrue(player.currentLyrics.isEmpty)
        XCTAssertTrue(player.parsedSyncedLyrics.isEmpty)
        await player.nextTrack()
        let isRead = await eventually { player.parsedSyncedLyrics.map(\.text) == ["Words beside it"] }
        XCTAssertTrue(isRead)
        await player.nextTrack()
        try await Task.sleep(for: .seconds(1))
        XCTAssertEqual(player.currentTrack?.title, "Cleared on the Mac")
        XCTAssertTrue(player.currentLyrics.isEmpty)
    }

    /// The times of "Tap to Sync" went only into the file beside the song. Older ones in the library came back the next time.
    func testTheTimesOfTapToSyncAreStillThereTheNextTime() async throws {
        let database = try LibraryDatabase(inMemory: true)
        var song = try writeSong("Timed")
        song.lyricsPlain = "Words"
        song.lyricsSyncedLRC = "[00:09.00]Words"
        let other = try writeSong("Other")
        try await database.upsertTracks([song, other])
        let player = try makePlayer(database: database)
        defer { player.stopPlayback() }

        await player.play(tracks: [song, other], startingAt: 0)
        let isLoaded = await eventually { player.parsedSyncedLyrics.map(\.timestampSeconds) == [9] }
        XCTAssertTrue(isLoaded)
        try await player.saveSyncedLRC("[00:02.00]Words", for: song)
        XCTAssertEqual(player.parsedSyncedLyrics.map(\.timestampSeconds), [2])
        await player.play(tracks: [other, song], startingAt: 0)
        await player.nextTrack()
        let isRead = await eventually { !player.parsedSyncedLyrics.isEmpty }
        XCTAssertTrue(isRead)
        XCTAssertEqual(player.currentTrack?.id, song.id)
        XCTAssertEqual(player.parsedSyncedLyrics.map(\.timestampSeconds), [2])
        let kept = try await database.fetchLyrics(trackID: song.id)
        XCTAssertEqual(kept.plain, "Words")
    }

    /// The next sync with the Mac brought its old times back, and the Mac never heard of the new ones.
    func testTheTimesOfTapToSyncOutlastASyncWithTheMac() async throws {
        let database = try LibraryDatabase(inMemory: true)
        var song = try writeSong("Timed here")
        song.lyricsPlain = "Words"
        song.lyricsSyncedLRC = "[00:09.00]Words"
        song.tagsUpdatedAt = Date(timeIntervalSinceNow: -3_600)
        try await database.upsertTracks([song])
        let player = try makePlayer(database: database)
        defer { player.stopPlayback() }
        try await player.saveSyncedLRC("[00:02.00]Words", for: song)

        let kept = try await database.fetchTrack(id: song.id)
        let row = try XCTUnwrap(kept)
        XCTAssertEqual(row.lyricsSyncedLRC, "[00:02.00]Words")
        XCTAssertEqual(row.userEditedFields, [TrackMetadataField.lyrics.rawValue])
        let log = try await database.fetchChangeLog(afterSeq: 0)
        XCTAssertTrue(log.contains { $0.op == .tagEdit && $0.entityID == song.id.uuidString }, "The Mac has to hear of it")
        let merged = SyncMergeEngine.mergePulledTrack(local: row, localPeerID: "phone", remote: song, remoteOrigin: "mac")
        XCTAssertEqual(merged.lyricsSyncedLRC, "[00:02.00]Words")
        XCTAssertEqual(merged.lyricsPlain, "Words")
    }

    /// Words without times, typed in the tag editor under "Synced", showed as "No Lyrics".
    func testWordsWithoutTimesUnderSyncedAreShown() async throws {
        let database = try LibraryDatabase(inMemory: true)
        var song = try writeSong("Untimed")
        song.lyricsSyncedLRC = "First line\nSecond line"
        song.userEditedFields = [TrackMetadataField.lyrics.rawValue]
        try await database.upsertTracks([song])
        let player = try makePlayer(database: database)
        defer { player.stopPlayback() }
        await player.play(tracks: [song], startingAt: 0)
        let isShown = await eventually { player.currentLyrics.plainText == "First line\nSecond line" }
        XCTAssertTrue(isShown, player.currentLyrics.plainText ?? "nothing")
    }

    /// The songs of a CUE album are one file on the phone. The words of one were shown with all the others.
    func testTimesOfASongInACueAlbumStayWithThatSong() async throws {
        let database = try LibraryDatabase(inMemory: true)
        var first = try writeSong("Album")
        first.cueSheetPath = "/Mac/Album.cue"
        first.cueTrackNumber = 1
        first.cueStartSeconds = 0
        first.cueEndSeconds = 0.5
        var second = first
        second.id = UUID()
        second.title = "Second"
        second.cueTrackNumber = 2
        second.cueStartSeconds = 0.5
        second.cueEndSeconds = nil
        try await database.upsertTracks([first, second])
        let player = try makePlayer(database: database)
        defer { player.stopPlayback() }
        try await player.saveSyncedLRC("[00:02.00]Words", for: first)
        let kept = try await database.fetchLyrics(trackID: first.id)
        XCTAssertEqual(kept.syncedLRC, "[00:02.00]Words")
        XCTAssertTrue(LyricsManager.loadLyrics(for: URL(fileURLWithPath: second.filePath), track: second).isEmpty)
    }

    /// A list in the car keeps its songs while it is on the screen. A song loved in the player and started again there had an
    /// empty heart, and the next tap loved it once more instead of taking the heart away.
    func testASongStartedAgainFromAListInTheCarHasItsHeart() async throws {
        let database = try LibraryDatabase(inMemory: true)
        let songs = [try writeSong("Loved in the car"), try writeSong("Not in the library")]
        try await database.upsertTracks([songs[0]])
        let player = try makePlayer(database: database)
        defer { player.stopPlayback() }
        let router = MobileIntentRouter(database: database, registerSystemObservers: false)
        router.attach(playbackController: player, database: database)
        var known = songs[0]
        known.isLoved = true
        player.songsInLibrary = { [known] ids in ids.contains(known.id) ? [known] : [] }

        await router.play(tracks: songs, startingAt: 0)
        XCTAssertEqual(player.queue.map(\.id), songs.map(\.id), "A song the library does not know plays as well")
        XCTAssertTrue(player.isCurrentTrackLoved)
        XCTAssertTrue(router.enqueueNext([songs[0]]))
        XCTAssertEqual(player.queue.map(\.isLoved), [true, true, false])
    }

    // MARK: - The radio

    /// Heart, bookmark and Play/Pause in Control Center, widgets and CarPlay meant the song paused before the radio.
    func testTheButtonsOutsideTheAppMeanTheStationWhileItIsOn() async throws {
        let database = try LibraryDatabase(inMemory: true)
        let song = try writeSong("Before")
        try await database.upsertTrack(song)
        let player = try makePlayer(database: database)
        defer { player.stopPlayback() }
        let router = MobileIntentRouter(database: database, registerSystemObservers: false)
        router.attach(playbackController: player, database: database)
        let radio = MobileRadioStore(userDefaults: try newDefaults())
        radio.attach(playback: player)
        player.enqueueLast([song])
        XCTAssertNil(router.isStationSongSaved)

        radio.player.play(station: InternetRadioStation(name: "Night Radio", streamURL: "https://radio.invalid/live.mp3"))
        XCTAssertEqual(router.isStationSongSaved, false)
        let loved = await router.toggleLoveCurrentTrack()
        let marked = await router.bookmarkCurrentTrack()
        XCTAssertFalse(loved, "The station has announced nothing yet")
        XCTAssertFalse(marked)
        XCTAssertTrue(radio.discoveryBookmarks.isEmpty, "The station's name is not a song")
        XCTAssertFalse(player.isCurrentTrackLoved)
        XCTAssertTrue(player.currentTrackBookmarks.isEmpty)
        let stored = try await database.fetchTrack(id: song.id)
        XCTAssertEqual(stored?.isLoved, false)

        await router.togglePlayPause()
        XCTAssertFalse(radio.isOn)
        XCTAssertFalse(player.isPlaying, "The song before it stays quiet")
        await router.setPlaying(true)
        XCTAssertTrue(radio.isOn)
        XCTAssertFalse(player.isPlaying)

        // "Resume" with the name of the song in the car means that song.
        await router.resumeSong()
        XCTAssertNil(radio.player.systemStation)
        let songPlays = await eventually { player.isPlaying }
        XCTAssertTrue(songPlays)
        player.pausePlayback()

        // Without a station everything means the song again.
        radio.stop()
        let lovedSong = await router.toggleLoveCurrentTrack()
        XCTAssertTrue(lovedSong)
        XCTAssertTrue(player.isCurrentTrackLoved)
    }

    // MARK: - The queue

    /// With Repeat All the first song is decoded before the last one ends. Songs added in this time came a round later.
    func testSongsAddedAtTheEndOfARepeatedQueueFollowNext() async throws {
        let player = try makePlayer()
        defer { player.stopPlayback() }
        let one = try writeSong("One"), two = try writeSong("Two")
        let first = try writeSong("First"), second = try writeSong("Second")
        player.repeatMode = .all
        await player.play(tracks: [one, two], startingAt: 1)
        player.enqueueNext([first, second])
        player.engine.onGaplessTrackAdvanced?(one, player.engine.currentFormatSnapshot)
        let isShown = await eventually { player.currentTrack?.id == one.id }
        XCTAssertTrue(isShown)
        XCTAssertEqual(player.currentQueueIndex, 0)
        XCTAssertEqual(player.queue.map(\.title), ["One", "First", "Second", "Two"])

        // Without additions the queue simply begins again.
        await player.playQueueIndex(3)
        player.engine.onGaplessTrackAdvanced?(one, player.engine.currentFormatSnapshot)
        let isBack = await eventually { player.currentTrack?.id == one.id }
        XCTAssertTrue(isBack)
        XCTAssertEqual(player.currentQueueIndex, 0)
        XCTAssertEqual(player.queue.map(\.title), ["One", "First", "Second", "Two"])
    }

    /// The player gets the next song when the one before it begins. A heart or a new title given since then was gone from
    /// the player and the Lock Screen as soon as that song began, and the next tap there loved it "again".
    func testAHeartGivenToTheNextSongIsStillThereWhenItBegins() async throws {
        let player = try makePlayer()
        defer { player.stopPlayback() }
        let one = try writeSong("One"), two = try writeSong("Two")
        await player.play(tracks: [one, two], startingAt: 0)
        var edited = two
        edited.isLoved = true
        edited.rating = 80
        edited.title = "Two, corrected"
        player.syncUpdatedTrack(edited)
        player.engine.onGaplessTrackAdvanced?(two, player.engine.currentFormatSnapshot)
        let isShown = await eventually { player.currentTrack?.id == two.id }
        XCTAssertTrue(isShown)
        XCTAssertTrue(player.isCurrentTrackLoved)
        XCTAssertEqual(player.currentTrack?.isLoved, true)
        XCTAssertEqual(player.currentTrack?.rating, 80)
        XCTAssertEqual(player.currentTrack?.title, "Two, corrected")
    }

    /// An Album Session switches crossfade and Skip Silence off for its time. When the app was swiped away or ended by iOS
    /// in the middle, both stayed off for good.
    func testCrossfadeComesBackWhenTheAppEndedDuringAnAlbumSession() async throws {
        let defaults = try newDefaults()
        func start() throws -> MobilePlaybackController {
            MobilePlaybackController(
                database: try LibraryDatabase(inMemory: true), engine: MobileAudioEngine(enableAudioSession: false),
                musicDirectoryURL: folder, userDefaults: defaults, enableSystemIntegration: false
            )
        }
        let songs = [try writeSong("One"), try writeSong("Two")]
        let first = try start()
        first.crossfadeEnabled = true
        first.transitionSettings.skipSilenceEnabled = true
        await first.albumSessionController.startSession(
            albumKey: "artist|album", albumTitle: "Album", albumArtist: "Artist", tracks: songs, playback: first
        )
        XCTAssertFalse(first.crossfadeEnabled)
        first.engine.stop() // Nothing else runs any more: the app is gone.

        let second = try start()
        XCTAssertTrue(second.crossfadeEnabled)
        XCTAssertTrue(second.engine.crossfadeEnabled)
        XCTAssertTrue(second.transitionSettings.skipSilenceEnabled)

        // A session that ends as it should leaves nothing behind that a later start would bring back.
        await second.albumSessionController.startSession(
            albumKey: "artist|album", albumTitle: "Album", albumArtist: "Artist", tracks: songs, playback: second
        )
        await second.albumSessionController.endSession(playback: second)
        XCTAssertTrue(second.crossfadeEnabled)
        second.crossfadeEnabled = false
        second.stopPlayback()
        XCTAssertFalse(try start().crossfadeEnabled)
    }

    /// Crossfade and Skip Silence turned on in Settings during an Album Session went off again without a word when the
    /// session ended, and also when the app was started anew.
    func testCrossfadeTurnedOnDuringAnAlbumSessionStaysOn() async throws {
        let defaults = try newDefaults()
        func start() throws -> MobilePlaybackController {
            MobilePlaybackController(
                database: try LibraryDatabase(inMemory: true), engine: MobileAudioEngine(enableAudioSession: false),
                musicDirectoryURL: folder, userDefaults: defaults, enableSystemIntegration: false
            )
        }
        let songs = [try writeSong("One"), try writeSong("Two")]
        let first = try start()
        await first.albumSessionController.startSession(
            albumKey: "artist|album", albumTitle: "Album", albumArtist: "Artist", tracks: songs, playback: first
        )
        first.crossfadeEnabled = true
        await first.albumSessionController.endSession(playback: first)
        XCTAssertTrue(first.crossfadeEnabled)
        XCTAssertFalse(first.transitionSettings.skipSilenceEnabled)
        first.crossfadeEnabled = false

        await first.albumSessionController.startSession(
            albumKey: "artist|album", albumTitle: "Album", albumArtist: "Artist", tracks: songs, playback: first
        )
        first.transitionSettings.skipSilenceEnabled = true
        first.engine.stop() // Nothing else runs any more: the app is gone.
        let second = try start()
        XCTAssertTrue(second.transitionSettings.skipSilenceEnabled)
        XCTAssertFalse(second.crossfadeEnabled)
    }

    /// Pause on the Lock Screen ends the time iOS gives the app. What Pause writes needs time of its own: iOS ends an app
    /// that is suspended while it writes to the library, which lies in the folder shared with the widgets.
    func testPausingWithTheScreenOffHasTimeToSaveThePlace() async throws {
        let database = try LibraryDatabase(inMemory: true)
        let song = try writeSong("Long")
        try await database.upsertTracks([song])
        let player = try makePlayer(database: database)
        defer { player.stopPlayback() }
        await player.play(tracks: [song], startingAt: 0, sourceLabel: nil, elapsedSeconds: 25)
        XCTAssertTrue(player.isPlaying)
        player.pausePlayback()
        XCTAssertNil(player.lastSaveBeforeSleep, "On screen nothing has to be asked for")

        player.resumePlayback()
        player.handleEnterBackground()
        let plays = await eventually { player.isPlaying }
        XCTAssertTrue(plays)
        player.pausePlayback()
        let saving = try XCTUnwrap(player.lastSaveBeforeSleep)
        await saving.value
        let place = try await database.fetchTrack(id: song.id)?.resumePositionSeconds
        XCTAssertEqual(try XCTUnwrap(place), 25, accuracy: 6)
    }

    /// The end of the queue is noted after the music has fallen silent, so the time asked for at that moment ended too early.
    func testTheEndOfTheQueueWithTheScreenOffHasTimeToBeSaved() async throws {
        let stored = folder.appendingPathComponent("session.json")
        let player = MobilePlaybackController(
            database: try LibraryDatabase(inMemory: true), engine: MobileAudioEngine(enableAudioSession: false),
            musicDirectoryURL: folder, userDefaults: try newDefaults(), enableSystemIntegration: false, sessionStorageURL: stored
        )
        defer { player.stopPlayback() }
        await player.play(tracks: [try writeSong("Short")], startingAt: 0, sourceLabel: nil, elapsedSeconds: 58)
        player.handleEnterBackground()
        await player.backgroundSaveTask?.value
        await player.handleStreamCompleted()
        XCTAssertEqual(player.playbackStatus, .stopped)
        let saving = try XCTUnwrap(player.lastSaveBeforeSleep)
        await saving.value
        let session = MobilePlaybackController.loadImplicitSessionSnapshot(fileURL: stored, defaultsData: nil)
        XCTAssertEqual(try XCTUnwrap(session).elapsedSeconds, 0, "Play would begin in the song that has ended")
    }

    /// Songs are measured while others play. A song measured after it was handed to the player, or after the list it is
    /// started from was made, was played without its levelling until the app was started again.
    func testASongMeasuredMeanwhileIsPlayedWithItsLevelling() async throws {
        let player = try makePlayer()
        defer { player.stopPlayback() }
        let one = try writeSong("One"), two = try writeSong("Two")
        await player.play(tracks: [one, two], startingAt: 0)
        let isReady = await eventually { player.engine.decoderStream?.preloadedNextTrack?.id == two.id }
        XCTAssertTrue(isReady)
        player.applyComputedLoudness(trackID: two.id, result: ReplayGainResult(
            trackGainDb: -9.0, trackPeak: 0.5, integratedLUFS: -9.0, truePeak: 0.5
        ))
        let isTold = await eventually { player.engine.decoderStream?.preloadedNextTrack?.replayGainTrackDb == -9.0 }
        XCTAssertTrue(isTold, "The player goes on with the measured loudness")

        // `two` is the copy an album page still has.
        await player.play(tracks: [two], startingAt: 0)
        let gain = try XCTUnwrap(player.engine.currentFormatSnapshot.replayGainDB)
        XCTAssertEqual(gain, -9.0, accuracy: 0.01)
    }

    /// Every "Play Next" kept a whole copy of the queue. Now a step keeps only the songs it took out.
    func testUndoAndRedoGoThroughEveryStepWithoutCopiesOfTheQueue() async throws {
        let a = try writeSong("A"), b = try writeSong("B"), c = try writeSong("C"), d = try writeSong("D")
        let player = try makePlayer()
        defer { player.stopPlayback() }
        await player.play(tracks: [a, b], startingAt: 0)
        player.pausePlayback()
        var states = [player.queue.map(\.title)]
        player.enqueueNext([c])
        states.append(player.queue.map(\.title))
        player.enqueueLast([a])
        states.append(player.queue.map(\.title))
        player.moveQueueItem(from: [2], to: 1)
        states.append(player.queue.map(\.title))
        XCTAssertEqual(player.songsKeptForUndo, 0, "Every song is still in the queue")
        player.removeQueueItem(at: [2])
        states.append(player.queue.map(\.title))
        XCTAssertEqual(player.songsKeptForUndo, 1)
        player.clearUpcoming()
        states.append(player.queue.map(\.title))
        await player.play(tracks: [d], startingAt: 0)
        player.pausePlayback()
        states.append(player.queue.map(\.title))
        XCTAssertEqual(states, [
            ["A", "B"], ["A", "C", "B"], ["A", "C", "B", "A"], ["A", "B", "C", "A"],
            ["A", "B", "A"], ["A"], ["D"]
        ])

        for _ in 0..<2 {
            for state in states.dropLast().reversed() {
                player.undoLastQueueMutation()
                XCTAssertEqual(player.queue.map(\.title), state)
            }
            XCTAssertFalse(player.canUndoQueueMutation)
            for state in states.dropFirst() {
                player.redoLastQueueMutation()
                XCTAssertEqual(player.queue.map(\.title), state)
            }
            XCTAssertFalse(player.canRedoQueueMutation)
        }
    }

    /// A step falls away with a deleted song. The one before it still finds the songs that step would have brought back.
    func testUndoSkipsTheStepOfADeletedSongAndKeepsEdits() async throws {
        let a = try writeSong("A"), b = try writeSong("B"), c = try writeSong("C")
        let player = try makePlayer()
        defer { player.stopPlayback() }
        await player.play(tracks: [a], startingAt: 0)
        player.pausePlayback()
        player.enqueueLast([b])
        await player.play(tracks: [c], startingAt: 0)
        player.pausePlayback()
        player.removeTracks(withIDs: [b.id])
        XCTAssertTrue(player.canUndoQueueMutation)
        var edited = c
        edited.title = "C, edited"
        player.syncUpdatedTrack(edited)
        player.undoLastQueueMutation()
        XCTAssertEqual(player.queue.map(\.title), ["A"])
        XCTAssertFalse(player.canUndoQueueMutation)
        player.redoLastQueueMutation()
        XCTAssertEqual(player.queue.map(\.title), ["C, edited"])

        // A heart given after the change stays when the change is undone.
        player.enqueueLast([a])
        var loved = edited
        loved.isLoved = true
        player.syncUpdatedTrack(loved)
        player.undoLastQueueMutation()
        XCTAssertEqual(player.queue.map(\.isLoved), [true])
    }

    // MARK: - Look files

    /// Opening a look file set stage, meter, lyrics, waveform, saved colors and app icon back to their defaults.
    func testALookFileLeavesAloneWhatItDoesNotSay() throws {
        var current = StudioAppearancePreferences.default
        current.recentCustomHexes = ["#112233"]
        current.stageStyle = .vinylStage
        current.meterFace = .precisionIvory
        current.lyricsTreatment = .libretto
        current.spectrogramPalette = .thermalMastering
        current.waveformPresentation = .referenceSpectral
        var shared = StudioAppearancePreferences.default
        shared.scheme = .dark
        shared.zebraStyle = try XCTUnwrap(StudioZebraStyle.allCases.first { $0 != .off })

        // An older file, which does not know these six.
        var older = StudioThemeDocument(name: "Shared", appearance: shared)
        older.stageStyle = nil
        older.meterFace = nil
        older.linerTreatment = nil
        older.lyricsTreatment = nil
        older.spectrogramPalette = nil
        older.waveformPresentation = nil
        let look = older.mobileLook(keeping: current)
        XCTAssertEqual(look.scheme, .dark)
        XCTAssertEqual(look.zebraStyle, shared.zebraStyle)
        XCTAssertEqual(look.recentCustomHexes, ["#112233"])
        XCTAssertEqual(look.stageStyle, .vinylStage)
        XCTAssertEqual(look.meterFace, .precisionIvory)
        XCTAssertEqual(look.lyricsTreatment, .libretto)
        XCTAssertEqual(look.spectrogramPalette, .thermalMastering)
        XCTAssertEqual(look.waveformPresentation, .referenceSpectral)

        // A newer file says them, also when they are the standard ones.
        let newer = StudioThemeDocument(name: "Shared", appearance: shared).mobileLook(keeping: current)
        XCTAssertEqual(newer.stageStyle, shared.stageStyle)
        XCTAssertEqual(newer.meterFace, shared.meterFace)
        XCTAssertEqual(newer.waveformPresentation, shared.waveformPresentation)
        XCTAssertEqual(newer.recentCustomHexes, ["#112233"])
    }

    /// The Mac writes the frame around the cover into a look file. The iPhone neither read nor wrote it.
    @MainActor
    func testALookFileBringsItsFrameAroundTheCover() throws {
        var shared = MobileStudioSettings()
        shared.artworkFrame = .sleeve
        let file = try StudioThemeDocument.decodeValidated(from: shared.themeDocument.encodeValidated())
        XCTAssertEqual(file.artworkFrame, .sleeve)

        var mine = MobileStudioSettings()
        mine.open(file)
        XCTAssertEqual(mine.artworkFrame, .sleeve)
        // An older file says nothing about the frame.
        mine.open(StudioThemeDocument(name: "Older", appearance: .default))
        XCTAssertEqual(mine.artworkFrame, .sleeve)
    }

    /// While a station was on, the widget showed the song paused before it, beside a button that meant the station.
    @MainActor
    func testTheWidgetShowsTheStation() {
        func shown(_ announced: (artist: String, title: String)?, isPrivate: Bool = false) -> WidgetNowPlayingSnapshot {
            MobilePlaybackController.widgetSnapshot(
                station: "Night Radio", announced: announced, isOn: true, isPrivate: isPrivate,
                accent: "system", skin: "standard", savedQueue: nil
            )
        }
        XCTAssertEqual(shown(nil).title, "Night Radio")
        XCTAssertTrue(shown(nil).isPlaying)
        XCTAssertNil(shown(nil).trackID)
        let song = shown((artist: "Mira Lind", title: "Low Tide"))
        XCTAssertEqual([song.title, song.artist], ["Low Tide", "Mira Lind"])
        XCTAssertEqual(shown((artist: "", title: "Low Tide")).artist, "Night Radio")
        let hidden = shown((artist: "Mira Lind", title: "Low Tide"), isPrivate: true)
        XCTAssertEqual([hidden.title, hidden.artist], ["SonoKeep", ""])
    }
}

import XCTest
@testable import SonoKeepAudio
import SonoKeepCore
@testable import SonoKeep

/// Pages of the player that stay open while the music goes on.
@MainActor
final class MobileRound9PlayerTests: XCTestCase {
    private var folder: URL!

    override func setUp() async throws {
        try await super.setUp()
        folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("SonoKeepRound9Player-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: folder)
        try await super.tearDown()
    }

    private func makePlayer() throws -> MobilePlaybackController {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "audio.sonokeep.tests.round9player.\(UUID().uuidString)"))
        return MobilePlaybackController(
            database: try LibraryDatabase(inMemory: true),
            engine: MobileAudioEngine(enableAudioSession: false),
            musicDirectoryURL: folder, userDefaults: defaults, enableSystemIntegration: false
        )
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
        let track = Track(filePath: folder.appendingPathComponent("\(title).wav").path, format: .wav, sampleRate: 8_000,
                          bitDepth: 16, channels: 1, durationSeconds: 60, title: title, artists: ["Artist"], album: album)
        try file.write(to: URL(fileURLWithPath: track.filePath))
        return track
    }

    /// While lyrics were being timed the next song began, and nothing on the page led back.
    func testAPageCanGoBackToItsSongAfterTheMusicMovedOn() async throws {
        let player = try makePlayer()
        defer { player.stopPlayback() }
        let one = try writeSong("One"), two = try writeSong("Two"), three = try writeSong("Three")
        await player.play(tracks: [one, two, three], startingAt: 1)
        await player.returnToSong(one, at: 30)
        XCTAssertEqual(player.currentTrack?.id, one.id)
        XCTAssertEqual(player.currentQueueIndex, 0)
        XCTAssertGreaterThanOrEqual(player.currentTime, 29)
        XCTAssertEqual(player.queue.map(\.id), [one.id, two.id, three.id])

        // It has left the queue: it comes in behind the song that plays, and the others stay.
        await player.play(tracks: [two, three], startingAt: 0)
        await player.returnToSong(one, at: -3)
        XCTAssertEqual(player.currentTrack?.id, one.id)
        XCTAssertEqual(player.queue.map(\.id), [two.id, one.id, three.id])
    }

    /// Swiping the cover said "Next Album" on the last album too, and nothing happened.
    func testTheNextAlbumIsOnlyOfferedWhenOneFollows() async throws {
        let player = try makePlayer()
        defer { player.stopPlayback() }
        let one = try writeSong("One", album: "First"), two = try writeSong("Two", album: "First")
        let three = try writeSong("Three", album: "Second")
        XCTAssertNil(player.nextAlbumIndex)
        await player.play(tracks: [one, two, three], startingAt: 0)
        XCTAssertEqual(player.nextAlbumIndex, 2)
        await player.nextAlbum()
        XCTAssertEqual(player.currentTrack?.id, three.id)
        XCTAssertNil(player.nextAlbumIndex)
        player.repeatMode = .all
        XCTAssertEqual(player.nextAlbumIndex, 0)
    }

    /// The question for the new name closed when the next song began, and the typed name was gone.
    func testALoopCanBeRenamedAfterItsSongHasEnded() async throws {
        let player = try makePlayer()
        defer { player.stopPlayback() }
        let one = try writeSong("One"), two = try writeSong("Two")
        await player.play(tracks: [one, two], startingAt: 0)
        player.setABLoopStart(at: 10)
        XCTAssertTrue(player.setABLoopEnd(at: 20))
        let saved = await player.saveCurrentPracticeLoop(name: "Solo")
        let loop = try XCTUnwrap(saved)
        await player.playQueueIndex(1)
        let renamed = await player.renamePracticeLoop(loop, name: " Bridge ")
        XCTAssertTrue(renamed)
        XCTAssertFalse(player.currentTrackPracticeLoops.contains { $0.id == loop.id })
        await player.playQueueIndex(0)
        await player.refreshPracticeLoopsForCurrentTrack()
        XCTAssertEqual(player.currentTrackPracticeLoops.map(\.name), ["Bridge"])
    }

    /// Files for the equalizer often have the same name. Importing the second one removed the first preset unasked.
    func testAnImportedEqualizerFileDoesNotReplaceAPresetOfTheSameName() throws {
        let player = try makePlayer()
        var bass = EQSettings.flat
        bass.parametricBands = [EQBand(frequencyHz: 80, gainDb: 4)]
        var treble = EQSettings.flat
        treble.parametricBands = [EQBand(frequencyHz: 8_000, gainDb: -3)]

        let first = player.saveImportedEQPreset(name: "ParametricEQ", from: bass)
        let second = player.saveImportedEQPreset(name: "ParametricEQ", from: treble)
        XCTAssertEqual(first.name, "ParametricEQ")
        XCTAssertEqual(second.name, "ParametricEQ 2")
        XCTAssertEqual(player.customEQPresets.map(\.name), ["ParametricEQ", "ParametricEQ 2"])

        // The bands are read anew each time and have other identities, but sound the same.
        treble.parametricBands = [EQBand(frequencyHz: 8_000, gainDb: -3)]
        XCTAssertEqual(player.saveImportedEQPreset(name: "ParametricEQ", from: treble).id, second.id)
        XCTAssertEqual(player.customEQPresets.count, 2)
    }

    /// In Drive Mode and on the Living-Room Display a song whose file is gone was silent without a word.
    func testPagesOverThePlayerKnowWhyNothingIsHeard() async throws {
        let player = try makePlayer()
        defer { player.stopPlayback() }
        let here = try writeSong("Here"), gone = try writeSong("Gone")
        try FileManager.default.removeItem(atPath: gone.filePath)
        await player.play(tracks: [here, gone], startingAt: 0)
        XCTAssertNil(player.silenceReason)
        await player.playQueueIndex(1)
        XCTAssertNotNil(player.silenceReason)
        await player.playQueueIndex(0)
        XCTAssertNil(player.silenceReason)
    }

    /// Shuffle is locked during an Album Session. Ending it, now also from the song menu of the iPhone, frees it while
    /// the music goes on.
    func testEndingAnAlbumSessionFreesShuffleAndKeepsTheSong() async throws {
        let player = try makePlayer()
        defer { player.stopPlayback() }
        let songs = [try writeSong("One"), try writeSong("Two"), try writeSong("Three")]
        await player.albumSessionController.startSession(
            albumKey: "album", albumTitle: "Album", albumArtist: "Artist", tracks: songs, playback: player
        )
        XCTAssertTrue(player.albumSessionController.isSessionActive)
        player.cycleShuffleMode()
        XCTAssertEqual(player.shuffleMode, .off)
        let song = player.currentTrack?.id
        let record = await player.albumSessionController.endSession(playback: player)
        XCTAssertNotNil(record)
        XCTAssertEqual(player.currentTrack?.id, song)
        XCTAssertEqual(player.queue.count, 3)
        player.cycleShuffleMode()
        XCTAssertEqual(player.shuffleMode, .tracks)
    }
}

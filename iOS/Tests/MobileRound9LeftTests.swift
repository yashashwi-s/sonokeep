import XCTest
@testable import SonoKeepAudio
import SonoKeepCore
@testable import SonoKeep

/// What was still open in the player after the ninth round.
@MainActor
final class MobileRound9LeftTests: XCTestCase {
    private var folder: URL!

    override func setUp() async throws {
        try await super.setUp()
        folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("SonoKeepRound9Left-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: folder)
        try await super.tearDown()
    }

    private func makePlayer() throws -> MobilePlaybackController {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "audio.sonokeep.tests.round9left.\(UUID().uuidString)"))
        return MobilePlaybackController(
            database: try LibraryDatabase(inMemory: true),
            engine: MobileAudioEngine(enableAudioSession: false),
            musicDirectoryURL: folder, userDefaults: defaults, enableSystemIntegration: false
        )
    }

    /// Silence.
    private func writeSong(_ title: String, seconds: Int = 60) throws -> Track {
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
        let track = Track(filePath: folder.appendingPathComponent("\(title).wav").path, format: .wav, sampleRate: 8_000,
                          bitDepth: 16, channels: 1, durationSeconds: Double(seconds), title: title,
                          artists: ["Artist"], album: "Album")
        try file.write(to: URL(fileURLWithPath: track.filePath))
        return track
    }

    private func eventually(_ condition: () -> Bool) async -> Bool {
        for _ in 0..<1_500 {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return condition()
    }

    /// Takes the sound out of the buffer as the speaker would. Only for a player that is paused.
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

    /// Play repeated the song that had just been heard, although after a sleep timer it went on.
    func testPlayAfterStopAfterCurrentGoesOnWithTheNextSong() async throws {
        let one = try writeSong("One", seconds: 1), two = try writeSong("Two")
        for hasSleepTimer in [false, true] {
            let player = try makePlayer()
            defer { player.stopPlayback() }
            player.stopAfterCurrentTrack = true
            if hasSleepTimer { player.setSleepTimerEndOfSong() }
            await player.play(tracks: [one, two], startingAt: 0, sourceLabel: nil, elapsedSeconds: 0, startPaused: true)
            let isHeard = try await hearToTheEnd(player.engine)
            XCTAssertTrue(isHeard)
            await player.handleStreamCompleted()
            XCTAssertFalse(player.isPlaying)
            XCTAssertFalse(player.stopAfterCurrentTrack)
            XCTAssertEqual(player.sleepTimerMode, .off)
            XCTAssertEqual(player.currentTrack?.id, one.id)

            player.togglePlayPause()
            let goesOn = await eventually { player.currentTrack?.id == two.id && player.engine.status == .playing }
            XCTAssertTrue(goesOn)
            XCTAssertEqual(player.currentQueueIndex, 1)
        }
    }

    /// Repeat went on during an Album Session, although it is locked, and an iPad window said nothing about either button.
    func testRepeatAndShuffleStayLockedInAnAlbumSessionAndSaySo() async throws {
        let player = try makePlayer()
        defer { player.stopPlayback() }
        let songs = [try writeSong("One"), try writeSong("Two")]
        let window = IPadWorkspacePresentation()
        await player.play(tracks: songs, startingAt: 0)
        window.changeOrder(of: player) { player.cycleRepeatMode() }
        XCTAssertEqual(player.repeatMode, .all)
        XCTAssertNil(window.playerAnswer)

        await player.albumSessionController.startSession(
            albumKey: "album", albumTitle: "Album", albumArtist: "Artist", tracks: songs, playback: player
        )
        XCTAssertEqual(player.repeatMode, .off)
        window.changeOrder(of: player) { player.cycleRepeatMode() }
        XCTAssertEqual(player.repeatMode, .off)
        XCTAssertNotNil(window.playerAnswer)
        window.playerAnswer = nil
        window.changeOrder(of: player) { player.toggleShuffle() }
        XCTAssertFalse(player.isShuffled)
        XCTAssertNotNil(window.playerAnswer)

        await player.albumSessionController.endSession(playback: player)
        XCTAssertEqual(player.repeatMode, .all, "What was set before the session is back")
        player.cycleRepeatMode()
        XCTAssertEqual(player.repeatMode, .one)
    }

    /// On the iPad a bookmark from the cover or Command-B gave no answer.
    func testAnIPadWindowAnswersToABookmark() async throws {
        let player = try makePlayer()
        defer { player.stopPlayback() }
        await player.play(tracks: [try writeSong("One")], startingAt: 0)
        await player.refreshBookmarksForCurrentTrack()
        let window = IPadWorkspacePresentation()
        await window.addBookmark(at: 5, in: player)
        XCTAssertEqual(player.currentTrackBookmarks.count, 1)
        XCTAssertEqual(window.playerAnswer?.symbol, "bookmark.fill")
    }
}

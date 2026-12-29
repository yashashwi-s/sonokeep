import SQLite3
import XCTest
@testable import SonoKeepAudio
import SonoKeepCore
@testable import SonoKeep

/// Taps that failed without a word, or did nothing.
@MainActor
final class MobileSilentFailureTests: XCTestCase {
    private var folder: URL!

    override func setUp() async throws {
        try await super.setUp()
        folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("SonoKeepSilentFailure-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: folder)
        try await super.tearDown()
    }

    private func makeDefaults() throws -> UserDefaults {
        try XCTUnwrap(UserDefaults(suiteName: "audio.sonokeep.tests.silent.\(UUID().uuidString)"))
    }

    private func makePlayer(database: LibraryDatabase? = nil) throws -> MobilePlaybackController {
        MobilePlaybackController(
            database: try database ?? LibraryDatabase(inMemory: true),
            engine: MobileAudioEngine(enableAudioSession: false),
            musicDirectoryURL: folder, userDefaults: try makeDefaults(), enableSystemIntegration: false
        )
    }

    private func song(_ title: String) -> Track {
        Track(filePath: folder.appendingPathComponent("\(title).wav").path, format: .wav, sampleRate: 8_000,
              bitDepth: 16, channels: 1, durationSeconds: 60, title: title, artists: ["Artist"], album: "Album")
    }

    /// A minute of silence.
    private func writeSong(_ title: String) throws -> Track {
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
        let track = song(title)
        try file.write(to: URL(fileURLWithPath: track.filePath))
        return track
    }

    /// A tap on a song whose file is gone only changed the title in the mini player. The reason stood in the full
    /// player, which nobody had a reason to open.
    func testTheMiniPlayerSaysWhyATappedSongIsNotHeard() async throws {
        let player = try makePlayer()
        defer { player.stopPlayback() }
        await player.play(tracks: [song("Gone")], startingAt: 0)
        XCTAssertFalse(player.isPlaying)

        let state = IPadNowPlayingState(from: player)
        let problem = try XCTUnwrap(state.lastPlaybackError)
        let twoLines = MiniPlayerMetadata(track: state.currentTrack, template: .default, problem: problem)
        XCTAssertEqual(twoLines.title, "Gone")
        XCTAssertEqual(twoLines.subtitle, problem)
        XCTAssertTrue(twoLines.warnsInSubtitle)
        let oneLine = MiniPlayerMetadata(track: state.currentTrack, template: .default, problem: problem, oneLine: true)
        XCTAssertEqual(oneLine.title, problem)
        XCTAssertTrue(oneLine.warnsInTitle)

        let fine = MiniPlayerMetadata(track: state.currentTrack, template: .default, oneLine: true)
        XCTAssertEqual(fine.title, "Gone")
        XCTAssertFalse(fine.warnsInTitle)
        XCTAssertFalse(fine.warnsInSubtitle)
    }

    /// Home shows a play button beside a saved queue. While the music was paused, also right after the start of the app,
    /// a tap only loaded the queue. When all its songs were deleted, the reason stood on the queue page alone.
    func testASavedQueueOnHomePlaysAndSaysWhyItCannot() async throws {
        let database = try LibraryDatabase(inMemory: true)
        let songs = [try writeSong("First"), try writeSong("Second")]
        try await database.upsertTracks(songs)
        let queue = SavedQueue(name: "Evening", trackIDs: [songs[1].id])
        let emptied = SavedQueue(name: "Deleted", trackIDs: [UUID()])
        try await database.upsertSavedQueue(queue)
        try await database.upsertSavedQueue(emptied)
        let player = try makePlayer(database: database)
        defer { player.stopPlayback() }
        let store = MobileLibraryStore(database: database, inMemory: true, musicDirectoryURL: folder,
                                       userDefaults: try makeDefaults())
        store.attachPlaybackController(player)
        var problems: [String] = []
        store.onSavedQueueProblem = { problems.append($0) }

        await player.play(tracks: [songs[0]], startingAt: 0)
        player.pausePlayback()
        XCTAssertFalse(player.isPlaying)
        await store.onSwitchSavedQueue?(queue.id)
        XCTAssertEqual(player.currentTrack?.id, songs[1].id)
        XCTAssertTrue(player.isPlaying)
        XCTAssertTrue(problems.isEmpty)

        await store.onSwitchSavedQueue?(emptied.id)
        XCTAssertEqual(problems.count, 1)
        XCTAssertNil(player.queueError, "The window shows it, the queue page must not show it again")
        XCTAssertEqual(player.activeSavedQueueID, queue.id)
    }

    /// B before A was ignored, but the button answered as if it had worked.
    func testTheEndOfALoopBeforeItsStartIsRefused() async throws {
        let player = try makePlayer()
        defer { player.stopPlayback() }
        await player.play(tracks: [try writeSong("Loop")], startingAt: 0)
        player.pausePlayback()
        player.setABLoopStart(at: 30)
        XCTAssertFalse(player.setABLoopEnd(at: 10))
        XCTAssertNil(player.abLoopEndSeconds)
        XCTAssertTrue(player.setABLoopEnd(at: 40))
        XCTAssertFalse(player.setABLoopEnd(at: 10))
        XCTAssertEqual(player.abLoopStartSeconds, 30)
        XCTAssertEqual(player.abLoopEndSeconds, 40)
    }

    /// Siri and the player said "Bookmark added" although the library had not kept it.
    func testABookmarkOrLoopThatCannotBeSavedSaysSo() async throws {
        let url = folder.appendingPathComponent("marks.sqlite")
        let database = try LibraryDatabase(url: url)
        var handle: OpaquePointer?
        XCTAssertEqual(sqlite3_open(url.path, &handle), SQLITE_OK)
        let connection = try XCTUnwrap(handle)
        defer { sqlite3_close(connection) }
        let player = try makePlayer(database: database)
        defer { player.stopPlayback() }
        await player.play(tracks: [try writeSong("Marks")], startingAt: 0)
        player.pausePlayback()
        player.setABLoopStart(at: 10)
        XCTAssertTrue(player.setABLoopEnd(at: 20))
        let firstSaved = await player.addBookmark(at: 5)
        let first = try XCTUnwrap(firstSaved)
        XCTAssertNil(player.markProblem)

        let refuse = """
        CREATE TRIGGER no_mark BEFORE INSERT ON track_bookmarks BEGIN SELECT RAISE(ABORT,'full'); END;
        CREATE TRIGGER no_loop BEFORE INSERT ON track_practice_loops BEGIN SELECT RAISE(ABORT,'full'); END;
        CREATE TRIGGER no_delete BEFORE DELETE ON track_bookmarks BEGIN SELECT RAISE(ABORT,'full'); END;
        """
        XCTAssertEqual(sqlite3_exec(connection, refuse, nil, nil, nil), SQLITE_OK)
        let bookmark = await player.addBookmark(at: 7)
        XCTAssertNil(bookmark)
        XCTAssertNotNil(player.markProblem)
        XCTAssertFalse(player.markProblemIsAboutLoop)
        let loop = await player.saveCurrentPracticeLoop()
        XCTAssertNil(loop)
        XCTAssertTrue(player.markProblemIsAboutLoop, "The practice page says it once, beside the loops")
        await player.deleteBookmark(first)
        XCTAssertFalse(player.markProblemIsAboutLoop)
        XCTAssertEqual(player.currentTrackBookmarks.map(\.id), [first.id])

        XCTAssertEqual(
            sqlite3_exec(connection, "DROP TRIGGER no_mark; DROP TRIGGER no_loop; DROP TRIGGER no_delete;", nil, nil, nil),
            SQLITE_OK
        )
        let second = await player.addBookmark(at: 7)
        XCTAssertNotNil(second)
        XCTAssertNil(player.markProblem, "The old reason goes when it works again")
    }
}

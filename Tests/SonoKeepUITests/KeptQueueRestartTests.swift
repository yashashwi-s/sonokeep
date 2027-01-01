import XCTest
import SonoKeepTestSupport
@testable import SonoKeepAudio
@testable import SonoKeepCore
@testable import SonoKeepUI

/// Quit and start again: the queue, the song on the player and its place.
@MainActor
final class KeptQueueRestartTests: XCTestCase {
    private var folder: URL!
    private var open: [AppState] = []

    override func setUp() async throws {
        try await super.setUp()
        folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("SonoKeepKeptQueue-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let made = folder!
        addTeardownBlock { try? FileManager.default.removeItem(at: made) }
    }

    override func tearDown() async throws {
        for state in open { state.playbackEngine.stop() }
        open = []
        try await super.tearDown()
    }

    private func start() -> AppState {
        let state = AppState(appDataDirectory: folder, inMemory: false, launchOverrides: LaunchOverrides(suppressOnboarding: true))
        open.append(state)
        return state
    }

    private func quit(_ state: AppState) {
        state.keepPlayerSettings(atQuit: true)
        state.keepQueue(atQuit: true)
        state.database.closeSynchronously()
    }

    private func queueFile(of state: AppState) -> URL {
        let name = KeptQueue.fileName(forLibraryAt: state.activeLibraryDirectory.standardizedFileURL.path)
        return folder.appendingPathComponent(name)
    }

    private func read(_ file: URL) -> KeptQueue? {
        (try? Data(contentsOf: file)).flatMap { KeptQueue(data: $0) }
    }

    /// A library with songs, all of them in the queue.
    private func startWithQueue(songs count: Int, at index: Int) async throws -> (state: AppState, songs: [Track]) {
        let state = start()
        await state.ensureBootstrapped()
        let songs = MacRobot.songs(count)
        try await state.database.upsertTracks(songs)
        await state.reloadTracksFromDatabase()
        state.queueManager.replaceQueue(songs.map(\.id), startAt: index, tracksByID: state.tracksByID)
        state.syncQueueSnapshot()
        return (state, songs)
    }

    func testTheQueueComesBackAndNothingPlays() async throws {
        let (first, songs) = try await startWithQueue(songs: 8, at: 3)
        first.wait(in: songs[3], at: 61)
        quit(first)

        let second = start()
        await second.ensureBootstrapped()
        XCTAssertEqual(second.queueTrackIDs, songs.map(\.id))
        XCTAssertEqual(second.queueCurrentIndex, 3)
        XCTAssertEqual(second.currentTrack?.id, songs[3].id)
        XCTAssertEqual(second.playbackProgress.currentTimeSeconds, 61)
        XCTAssertEqual(second.playbackStatus, .stopped)
        XCTAssertEqual(second.playbackEngine.status, .stopped)
        XCTAssertNil(second.playbackEngine.currentTrack)
        XCTAssertFalse(second.playbackEngine.isExclusiveModeActive)
    }

    func testTheShuffledOrderAndTheWayBackFromIt() async throws {
        let (first, songs) = try await startWithQueue(songs: 30, at: 4)
        first.shuffleMode = .tracks
        let shuffled = first.queueTrackIDs
        XCTAssertNotEqual(shuffled, songs.map(\.id))
        quit(first)

        let second = start()
        await second.ensureBootstrapped()
        XCTAssertEqual(second.shuffleMode, .tracks)
        XCTAssertEqual(second.queueTrackIDs, shuffled)
        second.shuffleMode = .off
        XCTAssertEqual(second.queueTrackIDs, songs.map(\.id))
        XCTAssertEqual(second.queueManager.currentTrackID, songs[4].id)
    }

    /// Songs on a drive that is away are in the library and stay. Deleted ones are left out.
    func testDeletedSongsAreLeftOutAndOfflineOnesStay() async throws {
        let (first, songs) = try await startWithQueue(songs: 6, at: 2)
        var away = songs[4]
        away.isOffline = true
        try await first.database.upsertTracks([away])
        quit(first)
        let between = try LibraryDatabase(url: folder.appendingPathComponent("library.sqlite"))
        try await between.deleteTracks(ids: [songs[0].id, songs[5].id])
        between.closeSynchronously()

        let second = start()
        await second.ensureBootstrapped()
        XCTAssertEqual(second.queueTrackIDs, songs[1...4].map(\.id))
        XCTAssertEqual(second.currentTrack?.id, songs[2].id)
    }

    /// The queue is still empty then, and would take the place of the kept one.
    func testNothingIsWrittenBeforeTheQueueIsBack() async throws {
        let (first, songs) = try await startWithQueue(songs: 5, at: 1)
        let file = queueFile(of: first)
        quit(first)
        let second = start()
        second.keepQueue(atQuit: true)
        XCTAssertEqual(read(file)?.queue, songs.map(\.id))
        await second.ensureBootstrapped()
        XCTAssertEqual(second.queueTrackIDs.count, 5)
        second.isSwitchingLibrary = true
        second.queueManager.clear()
        second.keepQueue(atQuit: true)
        XCTAssertEqual(read(file)?.queue, songs.map(\.id))
        second.isSwitchingLibrary = false
        second.keepQueue(atQuit: true)
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path), "an emptied queue stays empty")
    }

    func testWhatWasQueuedMeanwhileIsNotReplaced() async throws {
        let (first, songs) = try await startWithQueue(songs: 5, at: 1)
        quit(first)
        let second = start()
        second.queueManager.replaceQueue([songs[4].id])
        second.syncQueueSnapshot()
        await second.ensureBootstrapped()
        XCTAssertEqual(second.queueTrackIDs, [songs[4].id])
        XCTAssertNil(second.currentTrack)
    }

    func testEveryLibraryHasItsOwnQueue() async throws {
        let (first, songs) = try await startWithQueue(songs: 5, at: 1)
        let mainFile = queueFile(of: first)
        first.keepQueue(atQuit: true)
        let other = try first.createNewLibrary(name: "Other")
        let opened = await first.switchLibrary(to: other)
        XCTAssertTrue(opened.succeeded)
        XCTAssertNotEqual(queueFile(of: first), mainFile)
        quit(first)
        XCTAssertEqual(read(mainFile)?.queue, songs.map(\.id))

        let second = start()
        await second.ensureBootstrapped()
        XCTAssertEqual(second.activeLibraryDirectory.standardizedFileURL.path, first.activeLibraryDirectory.standardizedFileURL.path)
        XCTAssertEqual(second.queueTrackIDs, [])
        XCTAssertNil(second.currentTrack)
    }

    /// The drive of the library was away at the start, so the main library opened and the other one came back by a switch.
    /// The queue from the last Quit was empty then, and a few seconds later its file was deleted.
    func testTheQueueOfALibraryThatWasAwayComesBackWithTheSwitch() async throws {
        let first = start()
        await first.ensureBootstrapped()
        let other = try first.createNewLibrary(name: "Other")
        let isOpen = await first.switchLibrary(to: other).succeeded
        XCTAssertTrue(isOpen)
        let songs = MacRobot.songs(4)
        try await first.database.upsertTracks(songs)
        await first.reloadTracksFromDatabase()
        first.queueManager.replaceQueue(songs.map(\.id), startAt: 2, tracksByID: first.tracksByID)
        first.syncQueueSnapshot()
        first.wait(in: songs[2], at: 40)
        quit(first)

        let directory = URL(fileURLWithPath: other.directoryPath, isDirectory: true)
        let away = folder.appendingPathComponent("Away", isDirectory: true)
        try FileManager.default.moveItem(at: directory, to: away)
        let second = start()
        await second.ensureBootstrapped()
        XCTAssertEqual(second.activeLibraryDirectory.standardizedFileURL.path, folder.standardizedFileURL.path)
        try FileManager.default.moveItem(at: away, to: directory)
        let isBack = await second.switchLibrary(to: other).succeeded
        XCTAssertTrue(isBack)
        XCTAssertEqual(second.queueTrackIDs, songs.map(\.id))
        XCTAssertEqual(second.queueCurrentIndex, 2)
        XCTAssertEqual(second.currentTrack?.id, songs[2].id)
        XCTAssertEqual(second.playbackProgress.currentTimeSeconds, 40)
        XCTAssertEqual(second.playbackStatus, .stopped)
    }

    func testADamagedFileIsIgnored() async throws {
        let (first, songs) = try await startWithQueue(songs: 5, at: 1)
        let file = queueFile(of: first)
        quit(first)
        try Data("bplist00 damaged".utf8).write(to: file)
        let second = start()
        await second.ensureBootstrapped()
        XCTAssertEqual(second.queueTrackIDs, [])
        second.queueManager.replaceQueue([songs[2].id])
        second.keepQueue(atQuit: true)
        XCTAssertEqual(read(file)?.queue, [songs[2].id])
    }

    func testALongQueueIsNotWrittenForEverySong() async throws {
        let state = start()
        await state.ensureBootstrapped()
        let ids = (0..<10_001).map { _ in UUID() }
        state.queueManager.replaceQueue(ids)
        state.keepQueue()
        XCTAssertEqual(state.writtenQueue?.queue.currentIndex, 0)
        _ = state.queueManager.nextTrack(manual: true)
        state.keepQueue()
        XCTAssertEqual(state.writtenQueue?.queue.currentIndex, 0, "megabytes for every song")
        state.keepQueue(atQuit: true)
        XCTAssertEqual(read(queueFile(of: state))?.currentIndex, 1)
    }

    /// Without Quit: a crash or a Mac that lost its power.
    func testAChangeIsWrittenSoon() async throws {
        let (state, songs) = try await startWithQueue(songs: 3, at: 0)
        let file = queueFile(of: state)
        let isWritten = await eventually(within: 20) { self.read(file)?.queue == songs.map(\.id) }
        XCTAssertTrue(isWritten)
    }
}

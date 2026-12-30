import Combine
import XCTest
import SonoKeepAudio
import SonoKeepCore
@testable import SonoKeep

/// The player, its queue and the pages that open from it.
final class MobilePlayerPagesTests: XCTestCase {
    private var folder: URL!
    private var database: LibraryDatabase!

    override func setUpWithError() throws {
        try super.setUpWithError()
        folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("SonoKeepPlayerPages-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        database = try LibraryDatabase(inMemory: true)
    }

    override func tearDownWithError() throws {
        database?.closeSynchronously()
        try? FileManager.default.removeItem(at: folder)
        try super.tearDownWithError()
    }

    /// Silence that a decoder accepts. Long enough not to end or to count as played by itself on a slow machine.
    private func writeSong(_ title: String, seconds: Int = 12) throws -> Track {
        let url = folder.appendingPathComponent("\(title).wav")
        let rate = 48_000
        let sound = Data(count: rate * 2 * seconds)
        var file = Data()
        func text(_ value: String) { file.append(contentsOf: Array(value.utf8)) }
        func number<T: FixedWidthInteger>(_ value: T) {
            withUnsafeBytes(of: value.littleEndian) { file.append(contentsOf: $0) }
        }
        text("RIFF"); number(UInt32(36 + sound.count)); text("WAVE")
        text("fmt "); number(UInt32(16)); number(UInt16(1)); number(UInt16(1))
        number(UInt32(rate)); number(UInt32(rate * 2)); number(UInt16(2)); number(UInt16(16))
        text("data"); number(UInt32(sound.count))
        file.append(sound)
        try file.write(to: url)
        return Track(filePath: url.path, format: .wav, sampleRate: rate, bitDepth: 16, channels: 1,
                     durationSeconds: Double(seconds), isLossless: true, title: title, artists: ["Artist"], album: "Album")
    }

    @MainActor
    private func songs(_ titles: String...) async throws -> [Track] {
        let tracks = try titles.map { try writeSong($0) }
        try await database.upsertTracks(tracks)
        return tracks
    }

    @MainActor
    private func makePlayer() -> MobilePlaybackController {
        let suite = "audio.sonokeep.tests.playerpages.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        return MobilePlaybackController(
            database: database, engine: MobileAudioEngine(enableAudioSession: false),
            musicDirectoryURL: folder, userDefaults: defaults, enableSystemIntegration: false
        )
    }

    /// The library answers nobody until the semaphore is signalled. The task gives false when that never happened.
    @MainActor
    private func occupyLibrary(until goOn: DispatchSemaphore) async throws -> Task<Bool, Never> {
        let library: LibraryDatabase = try XCTUnwrap(database)
        let begun = expectation(description: "the library is busy")
        let busy = Task<Bool, Never>.detached {
            await library.stayBusy(until: goOn) { begun.fulfill() }
        }
        await fulfillment(of: [begun], timeout: 30)
        return busy
    }

    // MARK: - A sync brings another file

    /// The old file is deleted after this. The queue still had its place, and the song could not be played.
    @MainActor
    func testTheQueueKnowsTheNewFileBeforeTheOldOneGoes() async throws {
        let tracks = try await songs("One", "Two", "Three")
        let player = makePlayer()
        defer { player.stopPlayback() }
        await player.play(tracks: tracks, startingAt: 0)
        player.pausePlayback()
        func newFile(_ index: Int) -> Track {
            var song = tracks[index]
            song.filePath = folder.appendingPathComponent("New \(index).wav").path
            return song
        }
        XCTAssertTrue(player.takeNewFile(of: newFile(2)))
        XCTAssertEqual(player.queue[2].filePath, newFile(2).filePath)
        XCTAssertFalse(player.takeNewFile(of: newFile(0)), "It is still played from the old file")
        XCTAssertFalse(player.takeNewFile(of: newFile(1)), "It is ready to follow")
        XCTAssertEqual(player.queue.map(\.filePath), (0..<3).map { newFile($0).filePath })
    }

    // MARK: - Undo in the queue

    /// A song was added, the music went on to the next one. Undo takes the added song out and nothing else.
    @MainActor
    func testUndoOfAQueueChangeLeavesTheMusicAlone() async throws {
        let tracks = try await songs("One", "Two", "Three")
        let player = makePlayer()
        defer { player.stopPlayback() }
        await player.play(tracks: tracks, startingAt: 0)
        player.enqueueLast([tracks[0]])
        await player.nextTrack()
        player.pausePlayback()
        player.repeatMode = .all
        player.duration = 60
        player.currentTime = 21

        player.undoLastQueueMutation()
        XCTAssertEqual(player.queue.map(\.id), tracks.map(\.id))
        XCTAssertEqual(player.currentQueueIndex, 1)
        XCTAssertEqual(player.currentTrack?.id, tracks[1].id)
        XCTAssertEqual(player.currentTime, 21)
        XCTAssertFalse(player.isPlaying, "Undo must not start paused music")
        XCTAssertEqual(player.repeatMode, .all)

        player.redoLastQueueMutation()
        XCTAssertEqual(player.queue.count, 4)
        XCTAssertEqual(player.currentQueueIndex, 1)
        XCTAssertEqual(player.currentTime, 21)
    }

    @MainActor
    func testUndoFindsThePlayingCopyOfASongThatIsInTheQueueTwice() async throws {
        let tracks = try await songs("One", "Two")
        let player = makePlayer()
        defer { player.stopPlayback() }
        await player.play(tracks: [tracks[0], tracks[1], tracks[0]], startingAt: 2)
        player.pausePlayback()
        player.removeQueueItem(at: [0])
        XCTAssertEqual(player.currentQueueIndex, 1)
        player.undoLastQueueMutation()
        XCTAssertEqual(player.currentQueueIndex, 2)
        player.redoLastQueueMutation()
        XCTAssertEqual(player.currentQueueIndex, 1)

        let a = UUID(), b = UUID()
        XCTAssertEqual(MobilePlaybackController.occurrence(of: a, in: [a, b, a, b], nearest: 2), 2)
        XCTAssertEqual(MobilePlaybackController.occurrence(of: a, in: [a, b], nearest: 5), 0)
        XCTAssertNil(MobilePlaybackController.occurrence(of: a, in: [b], nearest: 0))
    }

    /// The song that played was taken out. Undo brings it back at its place in the song.
    @MainActor
    func testUndoOfRemovingThePlayingSongBringsItBack() async throws {
        let tracks = try await songs("One", "Two")
        let player = makePlayer()
        defer { player.stopPlayback() }
        await player.play(tracks: tracks, startingAt: 0)
        player.pausePlayback()
        player.seek(to: 0.75)
        player.removeQueueItem(at: [0])
        XCTAssertEqual(player.currentTrack?.id, tracks[1].id)
        player.undoLastQueueMutation()
        XCTAssertEqual(player.currentTrack?.id, tracks[0].id)
        XCTAssertEqual(player.currentQueueIndex, 0)
        XCTAssertEqual(player.currentTime, 0.75, accuracy: 0.03)
    }

    /// The added song itself plays and is paused. Undo takes it out, and the music stays paused.
    @MainActor
    func testUndoOfAddingTheSongThatPlaysDoesNotStartPausedMusic() async throws {
        let tracks = try await songs("One", "Two", "Three")
        let player = makePlayer()
        defer { player.stopPlayback() }
        await player.play(tracks: [tracks[0], tracks[1]], startingAt: 0)
        player.enqueueNext([tracks[2]])
        await player.nextTrack()
        XCTAssertEqual(player.currentTrack?.id, tracks[2].id)
        player.pausePlayback()
        player.undoLastQueueMutation()
        XCTAssertEqual(player.queue.map(\.id), [tracks[0].id, tracks[1].id])
        XCTAssertEqual(player.currentTrack?.id, tracks[0].id)
        XCTAssertFalse(player.isPlaying)
    }

    /// A song deleted from the library leaves the queue, and Undo does not bring back a row that cannot play.
    @MainActor
    func testDeletedSongsDoNotComeBackWithUndo() async throws {
        let tracks = try await songs("One", "Two", "Three")
        let player = makePlayer()
        defer { player.stopPlayback() }
        await player.play(tracks: [tracks[1], tracks[2]], startingAt: 0)
        player.enqueueLast([tracks[1]])
        player.enqueueLast([tracks[0]])
        player.pausePlayback()
        player.removeTracks(withIDs: [tracks[0].id])
        XCTAssertEqual(player.queue.map(\.id), [tracks[1], tracks[2], tracks[1]].map(\.id))
        XCTAssertTrue(player.canUndoQueueMutation, "Changes without the deleted song can still be undone")
        while player.canUndoQueueMutation { player.undoLastQueueMutation() }
        XCTAssertEqual(player.queue.map(\.id), [tracks[1].id, tracks[2].id])

        player.enqueueNext([tracks[0]])
        player.enqueueLast([tracks[1]])
        player.removeTracks(withIDs: [tracks[0].id])
        while player.canUndoQueueMutation { player.undoLastQueueMutation() }
        XCTAssertFalse(player.queue.contains { $0.id == tracks[0].id })
    }

    // MARK: - Play, pause and skip

    /// Skipping opens the next file for a moment. The button must not flicker to Play and back meanwhile.
    @MainActor
    func testPlayButtonStaysOnPauseWhileTheNextSongOpens() async throws {
        let tracks = try await songs("One", "Two", "Three")
        let player = makePlayer()
        defer { player.stopPlayback() }
        await player.play(tracks: tracks, startingAt: 0)
        XCTAssertTrue(player.isPlaying)
        var shown: [Bool] = []
        let watch = player.$isPlaying.sink { shown.append($0) }
        await player.nextTrack()
        await player.nextTrack()
        watch.cancel()
        XCTAssertEqual(player.currentTrack?.id, tracks[2].id)
        XCTAssertFalse(shown.contains(false))
    }

    /// Pause pressed before the song is open: it stays paused. Play pressed again: it starts.
    @MainActor
    func testPauseWhileASongIsOpeningCounts() async throws {
        let tracks = try await songs("One", "Two")
        let player = makePlayer()
        defer { player.stopPlayback() }
        let first = Task { @MainActor in await player.play(tracks: tracks, startingAt: 0) }
        for _ in 0..<1_000 where player.playbackStatus != .loading { await Task.yield() }
        XCTAssertEqual(player.playbackStatus, .loading)
        XCTAssertTrue(player.isPlaying, "The button answers before the file is open")
        player.togglePlayPause()
        XCTAssertFalse(player.isPlaying)
        await first.value
        XCTAssertFalse(player.isPlaying)
        XCTAssertEqual(player.playbackStatus, .paused)
        player.togglePlayPause()
        XCTAssertTrue(player.isPlaying)
    }

    @MainActor
    func testAfterAFailedStartTheButtonShowsPlayAndTheReason() async throws {
        let tracks = try await songs("One", "Two")
        try Data("not music".utf8).write(to: URL(fileURLWithPath: tracks[1].filePath))
        let player = makePlayer()
        defer { player.stopPlayback() }
        await player.play(tracks: tracks, startingAt: 0)
        await player.nextTrack()
        XCTAssertFalse(player.isPlaying)
        XCTAssertEqual(player.playbackStatus, .stopped)
        XCTAssertEqual(player.currentQueueIndex, 1)
        XCTAssertNotNil(player.lastPlaybackError)
    }

    /// The library can be busy for a while, for example with an import. Skipping must not wait for it.
    @MainActor
    func testSkippingDoesNotWaitForABusyLibrary() async throws {
        let tracks = try await songs("One", "Two")
        let player = makePlayer()
        defer { player.stopPlayback() }
        await player.play(tracks: tracks, startingAt: 0)
        await player.saveCurrentQueue(named: "Evening")
        await player.recordListeningElapsedForTesting(seconds: 31)

        let goOn = DispatchSemaphore(value: 0)
        let busy = try await occupyLibrary(until: goOn)
        await player.nextTrack()
        XCTAssertEqual(player.currentTrack?.id, tracks[1].id)
        // Another queue as well, although the place in the saved one has to be kept.
        await player.play(tracks: [tracks[0]], startingAt: 0)
        player.pausePlayback()
        goOn.signal()
        let didNotWait = await busy.value
        XCTAssertTrue(didNotWait, "The music waited for the library")

        await player.waitForPendingQueueWrites()
        let history = try await database.fetchPlayHistory(from: nil, to: nil, limit: 10)
        XCTAssertEqual(history.map(\.trackID), [tracks[0].id])
        let place = try await database.fetchSavedQueues().first?.currentIndex
        XCTAssertEqual(place, 1)
    }

    /// Going back to a saved queue has to wait for a busy library. Music started meanwhile is not interrupted later.
    @MainActor
    func testMusicStartedWhileASavedQueueIsLoadingWins() async throws {
        let tracks = try await songs("One", "Two", "Three")
        let player = makePlayer()
        defer { player.stopPlayback() }
        await player.play(tracks: tracks, startingAt: 0)
        await player.saveCurrentQueue(named: "Evening")
        let evening = try XCTUnwrap(player.activeSavedQueueID)

        let goOn = DispatchSemaphore(value: 0)
        let busy = try await occupyLibrary(until: goOn)
        await player.play(tracks: [tracks[1]], startingAt: 0)
        var asked = false
        let goingBack = Task { @MainActor in
            asked = true
            await player.switchToSavedQueue(evening)
        }
        while !asked { await Task.yield() }
        await player.play(tracks: [tracks[2]], startingAt: 0)
        player.pausePlayback()
        goOn.signal()
        _ = await busy.value
        await goingBack.value
        XCTAssertEqual(player.queue.map(\.id), [tracks[2].id])
        XCTAssertNil(player.activeSavedQueueID)
    }

    // MARK: - Equalizer

    /// Scrolling the page with a finger on the curve must not change the sound. Only a handle can be dragged.
    func testOnlyATouchOnAHandleDragsABand() {
        let handles = (0..<10).map { CGPoint(x: 40 + CGFloat($0) * 28, y: 86) }
        XCTAssertEqual(EQHandleTouch.index(at: CGPoint(x: 70, y: 90), handles: handles), 1)
        XCTAssertEqual(EQHandleTouch.index(at: CGPoint(x: 292, y: 70), handles: handles), 9)
        XCTAssertNil(EQHandleTouch.index(at: CGPoint(x: 70, y: 20), handles: handles))
        XCTAssertNil(EQHandleTouch.index(at: CGPoint(x: 70, y: 150), handles: handles))
        XCTAssertNil(EQHandleTouch.index(at: CGPoint(x: 5, y: 86), handles: handles))
        XCTAssertNil(EQHandleTouch.index(at: .zero, handles: []))
    }

    @MainActor
    func testAnImpulseResponseIsCopiedAndLoadedAndCanBeReplaced() async throws {
        let name = "Room \(UUID().uuidString)"
        let file = URL(fileURLWithPath: try writeSong(name, seconds: 2).filePath)
        let player = makePlayer()
        try await player.loadImpulseResponse(from: file)
        let path = try XCTUnwrap(player.convolutionSettings.impulseFilePath)
        let copy = try XCTUnwrap(MobilePlaybackController.resolveImpulseURL(for: path))
        defer { try? FileManager.default.removeItem(at: copy) }
        XCTAssertTrue(FileManager.default.fileExists(atPath: copy.path))
        XCTAssertEqual(player.loadedImpulseInfo?.frameCount, 96_000)
        XCTAssertTrue(player.convolutionSettings.isEnabled)

        // The same name a second time replaces the copy and leaves nothing else behind.
        try await player.loadImpulseResponse(from: file)
        let names = try FileManager.default.contentsOfDirectory(atPath: copy.deletingLastPathComponent().path)
        XCTAssertEqual(names.filter { $0.contains(name) }.count, 1)
    }
}

private extension LibraryDatabase {
    /// Keeps the library occupied, as a large import does. False if nobody ended it.
    func stayBusy(until goOn: DispatchSemaphore, begun: @Sendable () -> Void) -> Bool {
        begun()
        return goOn.wait(timeout: .now() + 20) == .success
    }
}

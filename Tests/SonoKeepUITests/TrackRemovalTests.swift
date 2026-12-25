import Foundation
import SonoKeepTestSupport
import XCTest
@testable import SonoKeepCore
@testable import SonoKeepUI

@MainActor
final class TrackRemovalTests: XCTestCase {
    func testRemoveTracksFromManualPlaylistLeavesLibraryIntact() async throws {
        let state = AppState(inMemory: true)
        await state.ensureBootstrapped()

        let t1 = Track(filePath: "/tmp/sonokeep-test-1.flac", format: .flac, title: "Alpha", artists: ["Artist A"], album: "Album 1", trackNumber: 1)
        let t2 = Track(filePath: "/tmp/sonokeep-test-2.flac", format: .flac, title: "Beta", artists: ["Artist A"], album: "Album 1", trackNumber: 2)
        try await state.database.upsertTracks([t1, t2])
        await state.reloadTracksFromDatabase()

        await state.createManualPlaylist(name: "Favorites", trackIDs: [t1.id, t2.id])
        let playlist = try XCTUnwrap(state.manualPlaylists.first(where: { $0.name == "Favorites" }))
        XCTAssertEqual(playlist.trackIDs, [t1.id, t2.id])

        state.destination = .manualPlaylist(playlist.id)
        await state.removeTracks([t1.id], fromManualPlaylist: playlist.id)

        let updatedPlaylist = try XCTUnwrap(state.manualPlaylists.first(where: { $0.id == playlist.id }))
        XCTAssertEqual(updatedPlaylist.trackIDs, [t2.id])
        XCTAssertEqual(state.allTracks.count, 2, "Removing from a playlist must keep the track in the library")
    }

    func testRemoveTracksFromLibraryDeletesFromDBAndPlaylistsWithoutDeletingFileOnDisk() async throws {
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("sonokeep-rm-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let audioFile = tmpDir.appendingPathComponent("preserve-me.flac")
        try Data("audio-bytes".utf8).write(to: audioFile)

        let state = AppState(inMemory: true)
        await state.ensureBootstrapped()

        let t1 = Track(filePath: audioFile.path, format: .flac, title: "Preserve Disk File", artists: ["Artist B"], album: "Album 2", trackNumber: 1)
        let t2 = Track(filePath: tmpDir.appendingPathComponent("other.flac").path, format: .flac, title: "Keep Track", artists: ["Artist B"], album: "Album 2", trackNumber: 2)
        try await state.database.upsertTracks([t1, t2])
        await state.reloadTracksFromDatabase()

        await state.createManualPlaylist(name: "Mix", trackIDs: [t1.id, t2.id])
        await state.removeTracksFromLibrary([t1.id])

        XCTAssertEqual(state.allTracks.map(\.id), [t2.id])
        XCTAssertNil(state.tracksByID[t1.id])
        XCTAssertEqual(state.libraryStats.totalTracks, 1)
        let mix = try XCTUnwrap(state.manualPlaylists.first(where: { $0.name == "Mix" }))
        XCTAssertEqual(mix.trackIDs, [t2.id], "Removed library tracks must also be cleaned out of manual playlists")
        XCTAssertTrue(FileManager.default.fileExists(atPath: audioFile.path), "Remove from Library must never delete audio files on disk")
    }

    // MARK: - Undo

    private func library(songs: Int) async throws -> (AppState, [Track], UndoManager) {
        let state = AppState(inMemory: true)
        await state.ensureBootstrapped()
        let tracks = (1...songs).map { n -> Track in
            var track = Track(filePath: "/tmp/sonokeep-undo/\(n).flac", format: .flac, title: "Song \(n)", artists: ["Artist"], album: "Same Album")
            track.rating = 20 * (n % 6)
            track.playCount = n
            return track
        }
        try await state.database.upsertTracks(tracks)
        await state.reloadTracksFromDatabase()
        let undoManager = UndoManager()
        state.undoManager = undoManager
        return (state, tracks, undoManager)
    }

    private func wait(until condition: () -> Bool, _ message: String) async throws {
        let isMet = await eventually { condition() }
        XCTAssertTrue(isMet, message)
    }

    func testRemoveFromLibraryCanBeUndoneAndRedone() async throws {
        let (state, tracks, undoManager) = try await library(songs: 8)
        let ids = tracks.map(\.id)
        await state.createManualPlaylist(name: "Mix", trackIDs: [ids[3], ids[0], ids[3], ids[6]])
        let mix = try XCTUnwrap(state.manualPlaylists.first { $0.name == "Mix" })
        state.queueManager.replaceQueue([ids[0], ids[3], ids[5], ids[6]], startAt: 0)
        state.syncQueueSnapshot()
        let shown = state.allTracks
        let rows = state.displayedTracks.map(\.id)

        await state.removeTracksFromLibrary([ids[3], ids[6]])
        XCTAssertEqual(state.allTracks.count, 6)
        XCTAssertEqual(state.queueManager.queue, [ids[0], ids[5]])
        XCTAssertEqual(state.manualPlaylists.first { $0.id == mix.id }?.trackIDs, [ids[0]])
        XCTAssertNotNil(state.toast?.actionTitle)
        XCTAssertTrue(undoManager.canUndo)

        undoManager.undo()
        try await wait(until: { state.allTracks.count == 8 && state.queueManager.queue.count == 4 }, "Undo brings the songs back")
        XCTAssertEqual(state.allTracks, shown, "Every song with its data, in the same order")
        XCTAssertEqual(state.displayedTracks.map(\.id), rows)
        XCTAssertEqual(state.manualPlaylists.first { $0.id == mix.id }?.trackIDs, mix.trackIDs)
        XCTAssertEqual(state.queueManager.queue, [ids[0], ids[3], ids[5], ids[6]])
        XCTAssertEqual(state.libraryStats.totalTracks, 8)

        undoManager.redo()
        try await wait(until: { state.allTracks.count == 6 }, "Redo removes them again")
        XCTAssertEqual(state.manualPlaylists.first { $0.id == mix.id }?.trackIDs, [ids[0]])

        // Pressed faster than the library can follow.
        undoManager.undo()
        undoManager.redo()
        undoManager.undo()
        try await wait(until: { state.allTracks == shown && state.activeWriteOperationCount == 0 }, "The last step counts")
        try await Task.sleep(nanoseconds: 200_000_000)
        XCTAssertEqual(state.allTracks, shown)
        XCTAssertEqual(state.manualPlaylists.first { $0.id == mix.id }?.trackIDs, mix.trackIDs)
    }

    func testUndoButtonInTheMessageUsesUpTheMenuItem() async throws {
        let (state, tracks, undoManager) = try await library(songs: 3)
        await state.removeTracksFromLibrary([tracks[1].id])
        XCTAssertTrue(undoManager.canUndo)
        // The undo manager closes a step when the event is over, long before anyone can reach the button.
        try await wait(until: { undoManager.groupingLevel == 0 }, "The step is complete")
        state.triggerToastAction()
        XCTAssertFalse(undoManager.canUndo)
        try await wait(until: { state.allTracks.count == 3 }, "The button brings the song back")
        XCTAssertEqual(state.allTracks.map(\.id), tracks.map(\.id))
    }

    /// Moving duplicates to the Trash and filing albums have an undo of their own.
    func testRemovalInsideAnotherActionAddsNoUndoOfItsOwn() async throws {
        let (state, tracks, undoManager) = try await library(songs: 3)
        await state.removeTracksFromLibrary([tracks[0].id], undoable: false)
        XCTAssertEqual(state.allTracks.count, 2)
        XCTAssertFalse(undoManager.canUndo)
        XCTAssertNil(state.toast?.actionTitle)
    }

    func testQueueChangedAfterTheRemovalStaysAsItIs() async throws {
        let (state, tracks, undoManager) = try await library(songs: 4)
        let ids = tracks.map(\.id)
        state.queueManager.replaceQueue(ids, startAt: 0)
        state.syncQueueSnapshot()
        await state.removeTracksFromLibrary([ids[1]])
        state.queueManager.replaceQueue([ids[3], ids[2]], startAt: 0)
        state.syncQueueSnapshot()
        undoManager.undo()
        try await wait(until: { state.allTracks.count == 4 && state.activeWriteOperationCount == 0 }, "Undo brings the song back")
        XCTAssertEqual(state.queueManager.queue, [ids[3], ids[2]])
    }

    func testRemoveSourceWithDeleteTracksUpdatesStateAndPreservesFilesOnDisk() async throws {
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("sonokeep-rmsrc-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let audioFile = tmpDir.appendingPathComponent("keep-on-disk.flac")
        try Data("audio-bytes".utf8).write(to: audioFile)

        let state = AppState(inMemory: true)
        await state.ensureBootstrapped()

        let src = LibrarySource(name: "Removable Source", rootPath: tmpDir.path, lastScanDate: Date())
        try await state.database.upsertSource(src)
        state.sources = try await state.database.fetchSources()

        let t1 = Track(sourceID: src.id, filePath: audioFile.path, format: .flac, title: "Source Track", artists: ["Artist"], album: "Album")
        try await state.database.upsertTracks([t1])
        await state.reloadTracksFromDatabase()
        XCTAssertEqual(state.allTracks.count, 1)

        await state.removeSource(src, deleteTracks: true)
        XCTAssertTrue(state.sources.isEmpty)
        XCTAssertTrue(state.allTracks.isEmpty)
        XCTAssertNil(state.tracksByID[t1.id])
        XCTAssertEqual(state.libraryStats.totalTracks, 0)
        XCTAssertTrue(FileManager.default.fileExists(atPath: audioFile.path))
    }
}

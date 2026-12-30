import XCTest
import SonoKeepTestSupport
@testable import SonoKeepCore
@testable import SonoKeepUI

/// Edits of playlists and the queue that follow each other quickly, and the way back.
@MainActor
final class PlaylistEditTests: XCTestCase {
    private func library(_ tracks: [Track]) async throws -> AppState {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("SonoKeepEdits-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        let state = AppState(appDataDirectory: folder, inMemory: true, launchOverrides: LaunchOverrides(suppressOnboarding: true))
        await state.ensureBootstrapped()
        try await state.database.upsertTracks(tracks)
        await state.reloadTracksFromDatabase()
        return state
    }

    func testTwoQuickAdditionsBothStay() async throws {
        let songs = MacRobot.songs(3)
        let state = try await library(songs)
        await state.createManualPlaylist(name: "Mix", trackIDs: [songs[0].id])
        let playlist = try XCTUnwrap(state.manualPlaylists.first?.id)
        // The second one starts while the first is still being saved.
        let first = Task { await state.addTracks([songs[1].id], toManualPlaylist: playlist) }
        let second = Task { await state.addTracks([songs[2].id], toManualPlaylist: playlist) }
        await first.value
        await second.value
        XCTAssertEqual(state.manualPlaylists.first?.trackIDs, songs.map(\.id))
        let saved = try await state.database.fetchManualPlaylists()
        XCTAssertEqual(saved.first?.trackIDs, songs.map(\.id))
        XCTAssertEqual(state.playlistWritesUnderway, 0)
    }

    /// A song was added while the move into the folder was still being saved. The playlist went back to its old place.
    func testASongAddedDuringAMoveLeavesThePlaylistInItsFolder() async throws {
        let songs = MacRobot.songs(2)
        let state = try await library(songs)
        await state.createManualPlaylist(name: "Mix", trackIDs: [songs[0].id])
        await state.createPlaylistFolder(name: "Evening")
        let playlist = try XCTUnwrap(state.manualPlaylists.first?.id)
        let folder = try XCTUnwrap(state.playlistFolders.first?.id)
        let move = Task { await state.moveManualPlaylist(id: playlist, toFolder: folder) }
        let addition = Task { await state.addTracks([songs[1].id], toManualPlaylist: playlist) }
        await move.value
        await addition.value
        let saved = try await state.database.fetchManualPlaylists()
        for found in [state.manualPlaylists.first, saved.first] {
            XCTAssertEqual(found?.folderID, folder)
            XCTAssertEqual(found?.trackIDs, songs.map(\.id))
        }
        XCTAssertEqual(state.playlistWritesUnderway, 0)
    }

    func testANewPlaylistCanBeUndone() async throws {
        let songs = MacRobot.songs(3)
        let state = try await library(songs)
        let undo = UndoManager()
        state.undoManager = undo
        await state.createManualPlaylist(name: "From the selection", trackIDs: [songs[2].id, songs[0].id])
        XCTAssertTrue(undo.canUndo, "⌘Z would take back something older")
        undo.undo()
        let isGone = await eventually { state.manualPlaylists.isEmpty }
        XCTAssertTrue(isGone)
        undo.redo()
        let isBack = await eventually { state.manualPlaylists.first?.trackIDs == [songs[2].id, songs[0].id] }
        XCTAssertTrue(isBack)
        XCTAssertEqual(state.manualPlaylists.first?.name, "From the selection")
    }

    func testEveryReplacedQueueComesBackStepByStep() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("SonoKeepQueues-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let songs: [Track] = try (0..<6).map { number in
            let url = folder.appendingPathComponent("\(number).wav")
            try TestFixtures.writeTaggedWAV(to: url, title: "Song \(number)", durationSeconds: 20)
            return Track(filePath: url.path, format: .wav, durationSeconds: 20, title: "Song \(number)", artists: ["A"], album: "B")
        }
        let state = try await library(songs)
        let undo = UndoManager()
        undo.groupsByEvent = false
        state.undoManager = undo
        defer { state.playbackEngine.stop() }
        func play(_ tracks: ArraySlice<Track>) async {
            undo.beginUndoGrouping()
            await state.playTracks(Array(tracks))
            undo.endUndoGrouping()
        }
        await play(songs[0..<2])
        await play(songs[2..<4])
        await play(songs[4..<6])
        let ids = songs.map(\.id)
        let queues: [[UUID]] = [Array(ids[0..<2]), Array(ids[2..<4]), Array(ids[4..<6])]
        XCTAssertEqual(state.queueManager.queue, queues[2])
        for (step, back) in [(true, 1), (true, 0), (false, 1), (false, 2)] {
            if step { undo.undo() } else { undo.redo() }
            let isThere = await eventually { state.queueManager.queue == queues[back] }
            XCTAssertTrue(isThere, "queue \(back)")
        }
    }

    func testAnotherLibraryForgetsThePlaylistEditsOfEveryWindow() async throws {
        let songs = MacRobot.songs(2)
        let state = try await library(songs)
        await state.createManualPlaylist(name: "Mix", trackIDs: [songs[0].id])
        await state.createPlaylistFolder(name: "Evenings")
        let playlist = try XCTUnwrap(state.manualPlaylists.first?.id), folder = try XCTUnwrap(state.playlistFolders.first?.id)
        let second = state.makeSecondaryBrowserState()
        let undo = UndoManager()
        second.undoManager = undo
        await second.addTracks([songs[1].id], toManualPlaylist: playlist)
        XCTAssertTrue(undo.canUndo)
        state.invalidateAllRegisteredUndoManagers()
        XCTAssertFalse(undo.canUndo)
        await second.moveManualPlaylist(id: playlist, toFolder: folder)
        XCTAssertTrue(undo.canUndo)
        state.invalidateAllRegisteredUndoManagers()
        XCTAssertFalse(undo.canUndo)
    }
}

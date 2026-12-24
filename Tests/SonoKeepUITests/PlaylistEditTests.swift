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
}

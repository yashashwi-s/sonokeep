import XCTest
import SonoKeepTestSupport
@testable import SonoKeepCore
@testable import SonoKeepUI

/// ⌘Z takes back one's own change of a playlist and leaves alone what came in from elsewhere since.
@MainActor
final class PlaylistUndoWithTwoWindowsTests: XCTestCase {
    private func library(_ tracks: [Track]) async throws -> AppState {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("SonoKeepTwo-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        let state = AppState(appDataDirectory: folder, inMemory: true, launchOverrides: LaunchOverrides(suppressOnboarding: true))
        await state.ensureBootstrapped()
        try await state.database.upsertTracks(tracks)
        await state.reloadTracksFromDatabase()
        return state
    }

    func testUndoKeepsTheSongAddedInTheOtherWindow() async throws {
        let tracks = MacRobot.songs(3)
        let songs = tracks.map(\.id)
        let state = try await library(tracks)
        let second = state.makeSecondaryBrowserState()
        let undo = UndoManager()
        state.undoManager = undo
        second.undoManager = UndoManager()
        await state.createManualPlaylist(name: "Mix", trackIDs: [songs[0]])
        let playlist = try XCTUnwrap(state.manualPlaylists.first?.id)
        undo.removeAllActions()

        await state.addTracks([songs[1]], toManualPlaylist: playlist)
        await second.addTracks([songs[2]], toManualPlaylist: playlist)
        undo.undo()
        let isUndone = await eventually { state.manualPlaylists.first?.trackIDs == [songs[0], songs[2]] }
        XCTAssertTrue(isUndone, "\(state.manualPlaylists.first?.trackIDs.count ?? 0) songs")
        undo.redo()
        let isRedone = await eventually { state.manualPlaylists.first?.trackIDs == songs }
        XCTAssertTrue(isRedone)
        let isSaved = try await eventually { try await state.database.fetchManualPlaylists().first?.trackIDs == songs }
        XCTAssertTrue(isSaved)
    }

    func testRemovingSongsKeepsTheSelectionOfTheOtherWindow() async throws {
        let tracks = MacRobot.songs(2)
        let state = try await library(tracks)
        await state.createManualPlaylist(name: "Mix", trackIDs: tracks.map(\.id))
        let playlist = try XCTUnwrap(state.manualPlaylists.first?.id)
        let second = state.makeSecondaryBrowserState()
        state.selectedTrackIDs = [tracks[0].id]
        second.selectedTrackIDs = [tracks[0].id]
        await second.removeTracks([tracks[0].id], fromManualPlaylist: playlist)
        XCTAssertEqual(state.manualPlaylists.first?.trackIDs, [tracks[1].id])
        XCTAssertEqual(state.selectedTrackIDs, [tracks[0].id], "The song is still in the library, and selected there")
        XCTAssertTrue(second.selectedTrackIDs.isEmpty)
    }

    func testChangesAreTakenBackInTheListAsItIsNow() {
        let (a, b, c, d, e) = (UUID(), UUID(), UUID(), UUID(), UUID())
        func check(_ before: [UUID], _ after: [UUID], _ now: [UUID], _ expected: [UUID], line: UInt = #line) {
            XCTAssertEqual(AppState.repeating(from: before, to: after, in: now), expected, line: line)
        }
        check([a, b], [a], [a, b], [a])                             // nothing else happened
        check([a, b], [a], [a, b, c], [a, c])                       // another song was added
        check([a, c], [a, b, c], [a, c, d], [a, b, c, d])           // a removed song returns to its place
        check([b, c], [a, b, c], [d, b, c], [a, d, b, c])           // also to the first place
        check([c, b, a], [a, b, c], [c, b, d, a, e], [a, b, d, c, e]) // an order comes back, the new songs stay put
        check([a, b, c], [a, b], [a, c], [a])                       // a song removed elsewhere does not come back
        check([a, b], [a], [a, b, b], [a, b])                       // copies count for themselves
        check([a], [a, a, b], [a, c], [a, a, b, c])
    }
}

import XCTest
import SonoKeepTestSupport
@testable import SonoKeepCore
@testable import SonoKeepUI

/// Command-Z for names of playlists and folders, new folders and the rules of smart playlists.
@MainActor
final class PlaylistChangesUndoTests: XCTestCase {
    private func library() async throws -> AppState {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("SonoKeepNames-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        let state = AppState(appDataDirectory: folder, inMemory: true, launchOverrides: LaunchOverrides(suppressOnboarding: true))
        await state.ensureBootstrapped()
        return state
    }

    private func rules(_ word: String) -> SmartRuleGroup {
        SmartRuleGroup(matchMode: .all, children: [.predicate(SmartRulePredicate(field: .title, op: .contains, value: word))])
    }

    func testARenamedPlaylistGetsItsOldNameBackAndKeepsNewSongs() async throws {
        let state = try await library()
        let songs = MacRobot.songs(2)
        try await state.database.upsertTracks(songs)
        await state.reloadTracksFromDatabase()
        await state.createManualPlaylist(name: "Slow", trackIDs: [songs[0].id])
        let id = try XCTUnwrap(state.manualPlaylists.first?.id)
        let undo = UndoManager()
        state.undoManager = undo
        let renamed = await state.renameManualPlaylist(id: id, to: "Quiet")
        XCTAssertTrue(renamed)
        XCTAssertEqual(state.manualPlaylists.first?.name, "Quiet")
        XCTAssertTrue(undo.canUndo)

        // Another window adds a song.
        let second = state.makeSecondaryBrowserState()
        await second.addTracks([songs[1].id], toManualPlaylist: id)
        undo.undo()
        let isBack = await eventually { state.manualPlaylists.first?.name == "Slow" }
        XCTAssertTrue(isBack)
        XCTAssertEqual(state.manualPlaylists.first?.trackIDs, songs.map(\.id))
        undo.redo()
        let isRedone = await eventually { state.manualPlaylists.first?.name == "Quiet" }
        XCTAssertTrue(isRedone)

        // A name given elsewhere since then stays.
        state.undoManager = nil
        await state.renameManualPlaylist(id: id, to: "Late")
        undo.undo()
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(state.manualPlaylists.first?.name, "Late")
        let saved = try await state.database.fetchManualPlaylists()
        XCTAssertEqual(saved.first?.name, "Late")
    }

    func testANewFolderAndItsNameCanBeUndone() async throws {
        let state = try await library()
        let making = UndoManager()
        state.undoManager = making
        await state.createPlaylistFolder(name: "Evenings")
        let folder = try XCTUnwrap(state.playlistFolders.first?.id)
        let naming = UndoManager()
        state.undoManager = naming
        await state.renamePlaylistFolder(id: folder, to: "Nights")
        XCTAssertEqual(state.playlistFolders.map(\.name), ["Nights"])
        naming.undo()
        let isOld = await eventually { state.playlistFolders.map(\.name) == ["Evenings"] }
        XCTAssertTrue(isOld)

        state.undoManager = nil
        await state.createManualPlaylist(name: "Slow", folderID: folder)
        XCTAssertTrue(making.canUndo)
        // The window in front is the one where Command-Z is pressed.
        state.undoManager = making
        making.undo()
        let isGone = await eventually { state.playlistFolders.isEmpty }
        XCTAssertTrue(isGone)
        XCTAssertEqual(state.manualPlaylists.map(\.name), ["Slow"], "The playlist stays, on the top level")
        XCTAssertNil(state.manualPlaylists.first?.folderID)
        making.redo()
        let isBack = await eventually { state.manualPlaylists.first?.folderID == folder }
        XCTAssertTrue(isBack)
        XCTAssertEqual(state.playlistFolders.map(\.id), [folder])
    }

    func testRulesComeBackAndALaterNameStays() async throws {
        let state = try await library()
        let smart = SmartPlaylist(name: "Blue", rootGroup: rules("blue"))
        await state.upsertSmartPlaylist(smart)
        let undo = UndoManager()
        state.undoManager = undo
        var edited = try XCTUnwrap(state.smartPlaylists.first)
        edited.rootGroup = rules("green")
        edited.sortBy = .title
        await state.upsertSmartPlaylist(edited)
        XCTAssertTrue(undo.canUndo)

        state.undoManager = nil
        await state.renameSmartPlaylist(id: smart.id, to: "Green")
        XCTAssertEqual(state.smartPlaylists.first?.rootGroup, edited.rootGroup)
        state.undoManager = undo
        undo.undo()
        let isBack = await eventually { state.smartPlaylists.first?.rootGroup == smart.rootGroup }
        XCTAssertTrue(isBack)
        XCTAssertEqual(state.smartPlaylists.first?.sortBy, smart.sortBy)
        XCTAssertEqual(state.smartPlaylists.first?.name, "Green", "Renamed after the edit")
        undo.redo()
        let isRedone = await eventually { state.smartPlaylists.first?.rootGroup == edited.rootGroup }
        XCTAssertTrue(isRedone)
        let saved = try await state.database.fetchSmartPlaylists()
        XCTAssertEqual(saved.first?.sortBy, .title)
        XCTAssertEqual(saved.first?.name, "Green")
    }

    func testANewSmartPlaylistAndItsNameCanBeUndoneInTheSecondWindow() async throws {
        let state = try await library()
        let second = state.makeSecondaryBrowserState()
        let making = UndoManager()
        state.undoManager = making
        let smart = SmartPlaylist(name: "Blue", rootGroup: rules("blue"))
        await second.upsertSmartPlaylist(smart)
        XCTAssertEqual(second.smartPlaylists.map(\.name), ["Blue"])
        let naming = UndoManager()
        state.undoManager = naming
        await second.renameSmartPlaylist(id: smart.id, to: "Green")
        naming.undo()
        let isOld = await eventually { second.smartPlaylists.first?.name == "Blue" }
        XCTAssertTrue(isOld)
        state.undoManager = making
        making.undo()
        let isGone = await eventually { state.smartPlaylists.isEmpty && second.smartPlaylists.isEmpty }
        XCTAssertTrue(isGone)
        XCTAssertTrue(making.canRedo)
        state.invalidateAllRegisteredUndoManagers()
        XCTAssertFalse(making.canRedo, "Another library is open")
        XCTAssertFalse(naming.canRedo)
    }
}

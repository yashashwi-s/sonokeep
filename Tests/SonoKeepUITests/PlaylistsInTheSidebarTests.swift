import AppKit
import XCTest
import SonoKeepTestSupport
@testable import SonoKeepCore
@testable import SonoKeepUI

/// Playlists, smart playlists and folders: deleting them and the way back, their keys in the sidebar and their commands.
@MainActor
final class PlaylistsInTheSidebarTests: XCTestCase {
    private func library(_ tracks: [Track]) async throws -> AppState {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("SonoKeepLists-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        let state = AppState(appDataDirectory: folder, inMemory: true, launchOverrides: LaunchOverrides(suppressOnboarding: true))
        await state.ensureBootstrapped()
        try await state.database.upsertTracks(tracks)
        await state.reloadTracksFromDatabase()
        return state
    }

    // MARK: Deleting and the way back

    func testADeletedPlaylistComesBackAsItWas() async throws {
        let songs = MacRobot.songs(3)
        let state = try await library(songs)
        let undo = UndoManager()
        await state.createPlaylistFolder(name: "Evenings")
        let folder = try XCTUnwrap(state.playlistFolders.first?.id)
        let order = [songs[2].id, songs[0].id, songs[2].id, songs[1].id]
        let written = ManualPlaylist(name: "Slow", folderID: folder, trackIDs: order, dateCreated: Date(timeIntervalSince1970: 1_000), description: "For later")
        try await state.database.upsertManualPlaylist(written)
        await state.createManualPlaylist(name: "Zebra")
        let page = SidebarDestination.manualPlaylist(written.id)
        let other = state.makeSecondaryBrowserState()
        state.undoManager = undo
        state.destination = page
        state.searchQuery = "track"
        let front = state.activeTabID
        state.openNewTab(destination: page, title: "My evening")
        let named = state.activeTabID
        state.openNewTab(destination: page)
        let reused = state.activeTabID
        state.selectTab(id: front)
        other.destination = page
        let before = state.tabs

        await state.deleteManualPlaylist(id: written.id)
        XCTAssertEqual(state.manualPlaylists.map(\.name), ["Zebra"])
        XCTAssertEqual(Set(state.tabs.map(\.destination)), [.allTracks])
        XCTAssertEqual(other.destination, .allTracks)
        let index = try XCTUnwrap(state.tabs.firstIndex { $0.id == reused })
        state.tabs[index].destination = .albums

        for _ in 0..<2 {
            XCTAssertTrue(undo.canUndo)
            undo.undo()
            let isBack = await eventually { state.manualPlaylists.count == 2 && state.destination == page && other.destination == page }
            XCTAssertTrue(isBack, "\(state.destination) \(other.destination)")
            let playlist = try XCTUnwrap(state.manualPlaylists.first { $0.id == written.id })
            XCTAssertEqual(playlist.trackIDs, order)
            XCTAssertEqual(playlist.folderID, folder)
            XCTAssertEqual(playlist.name, "Slow")
            XCTAssertEqual(playlist.description, "For later")
            XCTAssertEqual(playlist.dateCreated, written.dateCreated)
            XCTAssertEqual(state.manualPlaylists.map(\.name), ["Slow", "Zebra"])
            for id in [front, named] {
                XCTAssertEqual(state.tabs.first { $0.id == id }, before.first { $0.id == id })
            }
            XCTAssertEqual(state.searchQuery, "track")
            XCTAssertEqual(state.tabs.first { $0.id == reused }?.destination, .albums, "this tab was used for something else")

            XCTAssertTrue(undo.canRedo)
            undo.redo()
            let isGone = await eventually { state.manualPlaylists.count == 1 && state.destination == .allTracks && other.destination == .allTracks }
            XCTAssertTrue(isGone)
        }
        let saved = try await state.database.fetchManualPlaylists()
        XCTAssertEqual(saved.map(\.name), ["Zebra"])
    }

    /// The iPhone takes the newer of a deletion and a change.
    func testAPlaylistThatComesBackIsNewerThanItsDeletion() async throws {
        let state = try await library([])
        let old = ManualPlaylist(name: "Old", dateCreated: Date(timeIntervalSince1970: 1_000), dateModified: Date(timeIntervalSince1970: 1_000))
        try await state.database.upsertManualPlaylist(old)
        await state.createManualPlaylist(name: "Other")
        let undo = UndoManager()
        state.undoManager = undo
        let start = Date()
        await state.deleteManualPlaylist(id: old.id)
        undo.undo()
        let isBack = await eventually { state.manualPlaylists.count == 2 }
        XCTAssertTrue(isBack)
        let modified = try XCTUnwrap(state.manualPlaylists.first { $0.id == old.id }?.dateModified)
        XCTAssertGreaterThanOrEqual(modified, start)
    }

    func testADeletedSmartPlaylistComesBackWithItsRules() async throws {
        let state = try await library(MacRobot.songs(3))
        let undo = UndoManager()
        state.undoManager = undo
        let rules = SmartRuleGroup(matchMode: .any, children: [.predicate(SmartRulePredicate(field: .title, op: .contains, value: "00001"))])
        let smart = SmartPlaylist(name: "One", rootGroup: rules, sortBy: .title, sortAscending: true, wholeAlbumsMode: true)
        await state.upsertSmartPlaylist(smart)
        state.destination = .smartPlaylist(smart.id)
        await state.deleteSmartPlaylist(id: smart.id)
        XCTAssertTrue(state.smartPlaylists.isEmpty)
        XCTAssertEqual(state.destination, .allTracks)
        undo.undo()
        let isBack = await eventually { state.destination == .smartPlaylist(smart.id) }
        XCTAssertTrue(isBack)
        var back = try XCTUnwrap(state.smartPlaylists.first)
        back.dateModified = smart.dateModified
        XCTAssertEqual(back, smart)
        undo.redo()
        let isGone = await eventually { state.smartPlaylists.isEmpty }
        XCTAssertTrue(isGone)
    }

    func testADeletedFolderComesBackWithWhatWasInIt() async throws {
        let songs = MacRobot.songs(2)
        let state = try await library(songs)
        let undo = UndoManager()
        await state.createPlaylistFolder(name: "First")
        await state.createPlaylistFolder(name: "Second")
        let first = try XCTUnwrap(state.playlistFolders.first { $0.name == "First" })
        let second = try XCTUnwrap(state.playlistFolders.first { $0.name == "Second" })
        await state.createPlaylistFolder(name: "Inner", parentID: first.id)
        await state.createManualPlaylist(name: "Inside", folderID: first.id, trackIDs: [songs[1].id, songs[1].id])
        await state.createManualPlaylist(name: "Outside")
        await state.createManualPlaylist(name: "Moved", folderID: first.id)
        let before = (state.playlistFolders, state.manualPlaylists)
        state.undoManager = undo
        for _ in 0..<2 {
            await state.deletePlaylistFolder(id: first.id)
            XCTAssertEqual(state.playlistFolders.count, 2)
            XCTAssertTrue(state.manualPlaylists.allSatisfy { $0.folderID == nil })
            undo.undo()
            let isBack = await eventually { state.playlistFolders == before.0 && state.manualPlaylists == before.1 }
            XCTAssertTrue(isBack)
        }
        // What was moved elsewhere since stays there.
        await state.deletePlaylistFolder(id: first.id)
        let moved = try XCTUnwrap(state.manualPlaylists.first { $0.name == "Moved" }?.id)
        state.undoManager = nil
        await state.moveManualPlaylist(id: moved, toFolder: second.id)
        undo.undo()
        let isBack = await eventually { state.manualPlaylists.first { $0.name == "Inside" }?.folderID == first.id }
        XCTAssertTrue(isBack)
        XCTAssertEqual(state.manualPlaylists.first { $0.id == moved }?.folderID, second.id)
    }
}

import AppKit
import XCTest
import SonoKeepTestSupport
@testable import SonoKeepCore
@testable import SonoKeepUI

/// The right-click menu of the song list.
@MainActor
final class SongMenuTests: XCTestCase {
    private func run(_ path: [String], in menu: NSMenu) throws {
        var menu = menu
        for title in path.dropLast() {
            menu = try XCTUnwrap(menu.items.first { $0.title == title }?.submenu, title)
        }
        let name = path.last ?? ""
        let item = try XCTUnwrap(menu.items.first { $0.title == name }, name)
        let action = try XCTUnwrap(item.action)
        NSApp.sendAction(action, to: item.target, from: item)
    }

    /// In a large library the menu knows its songs by their rows, and a scan moves the rows.
    func testAnOpenMenuKeepsItsSongsWhenNewOnesArrive() async throws {
        let robot = try await MacRobot(tracks: MacRobot.songs(400)) { state in
            state.virtualizationThreshold = 100
            state.sortSpec = TrackSortSpec(field: "title", ascending: true)
            state.destination = .allTracks
            await state.reloadTracksFromDatabase()
            await state.createManualPlaylist(name: "Several")
            await state.createManualPlaylist(name: "One")
        }
        defer { robot.close() }
        let state = robot.state
        XCTAssertTrue(state.isVirtualizedLibraryMode)
        let table = try XCTUnwrap(robot.table)
        await eventually { await robot.settle(0.1); return table.numberOfRows == 400 }
        let ids = try await state.virtualizedTrackStore.trackIDs(
            atRowIndexes: IndexSet(2...5), sort: state.virtualizedActiveSortSpec, virtualTags: state.virtualTags
        )
        XCTAssertEqual(ids.count, 4)

        table.selectRowIndexes(IndexSet(2...4), byExtendingSelection: false)
        await robot.settle(0.2)
        let several = try XCTUnwrap(table.onContextMenuRequested?(3))
        table.selectRowIndexes(IndexSet(integer: 5), byExtendingSelection: false)
        await robot.settle(0.2)
        let one = try XCTUnwrap(table.onContextMenuRequested?(5))
        await robot.settle(0.2)

        try await state.database.upsertTracks([Track(filePath: "/Records/new.flac", title: "A new song", artists: ["Z"], album: "Z")])
        await state.reloadTracksFromDatabase()
        await eventually { await robot.settle(0.1); return state.virtualizedRowCount == 401 }

        let add = String(localized: "Add to Playlist")
        try run([add, "Several"], in: several)
        try run([add, "One"], in: one)
        func songs(_ name: String) -> [UUID]? { state.manualPlaylists.first { $0.name == name }?.trackIDs }
        await eventually { songs("Several")?.isEmpty == false && songs("One")?.isEmpty == false }
        XCTAssertEqual(songs("Several"), Array(ids[0...2]))
        XCTAssertEqual(songs("One"), [ids[3]])
    }

    func testAGroupOffersPlaylists() async throws {
        let songs = MacRobot.songs(4, albums: 2)
        let robot = try await MacRobot(tracks: songs) { state in
            state.destination = .allTracks
            state.activeLayout.groupByField = "album"
            await state.createManualPlaylist(name: "Kept")
        }
        defer { robot.close() }
        let state = robot.state
        let table = try XCTUnwrap(robot.table)
        let isGrouped = await eventually { await robot.settle(0.1); return table.isGroupRow?(0) == true }
        XCTAssertTrue(isGrouped)
        let menu = try XCTUnwrap(table.onContextMenuRequested?(0))
        try run([String(localized: "Add to Playlist"), "Kept"], in: menu)
        await eventually { state.manualPlaylists.first?.trackIDs.isEmpty == false }
        XCTAssertEqual(state.manualPlaylists.first?.trackIDs, [songs[0].id, songs[1].id])
    }
}

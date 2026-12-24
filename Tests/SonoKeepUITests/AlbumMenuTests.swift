import AppKit
import SwiftUI
import XCTest
import SonoKeepTestSupport
@testable import SonoKeepCore
@testable import SonoKeepUI

/// The right-click menu of an album offers what the menu of a song does.
@MainActor
final class AlbumMenuTests: XCTestCase {
    private func menu(_ content: some View) throws -> NSMenu {
        guard #available(macOS 14.4, *) else { throw XCTSkip("menus of views can only be read from macOS 14.4") }
        let menu = NSHostingMenu(rootView: content)
        menu.update()
        guard !menu.items.isEmpty else { throw XCTSkip("the system did not build the menu") }
        return menu
    }

    func testAnAlbumOffersPlaylistsAndItsArtist() async throws {
        let robot = try await MacRobot(tracks: MacRobot.songs(4, albums: 1))
        defer { robot.close() }
        let state = robot.state
        await state.createManualPlaylist(name: "Evening")
        let songs = state.allTracks
        let titles = try menu(AlbumPlacesMenu(album: "Record", artist: "Host", appState: state) { songs })
            .items.filter { !$0.isSeparatorItem }.map(\.title)
        XCTAssertEqual(titles, [String(localized: "Add to Playlist"), String(localized: "Go to Artist")])
        let withoutArtist = try menu(AlbumPlacesMenu(album: "Record", artist: "", appState: state) { songs })
            .items.filter { !$0.isSeparatorItem }.map(\.title)
        XCTAssertEqual(withoutArtist, [String(localized: "Add to Playlist")])
    }

    func testTheMenuOfASongTakesTheSelectionOnlyWhenTheSongIsPartOfIt() {
        let songs = MacRobot.songs(4, albums: 1)
        let selected: Set<UUID> = [songs[3].id, songs[1].id]
        XCTAssertEqual(HybridAlbum.menuSongs(for: songs[1], in: songs, selected: selected).map(\.id), [songs[1].id, songs[3].id])
        XCTAssertEqual(HybridAlbum.menuSongs(for: songs[0], in: songs, selected: selected).map(\.id), [songs[0].id])
    }
}

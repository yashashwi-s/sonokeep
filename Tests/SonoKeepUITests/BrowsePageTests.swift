import AppKit
import XCTest
import SonoKeepTestSupport
@testable import SonoKeepCore
@testable import SonoKeepUI

/// Artists, Genres and Folders keep and show what was chosen.
@MainActor
final class BrowsePageTests: XCTestCase {
    /// Words with a translation that were put on the page as they are in the source.
    func testFilterNamesAreTranslated() throws {
        let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/SonoKeepUI")
        for (file, untranslated) in [
            ("Browser/YearsAndFormatsView.swift", "title: tier.rawValue"),
            ("Inspector/InspectorDrawerView.swift", "map { ($0, $0.rawValue) }"),
            ("Browser/AlbumGridView.swift", "Sort: \\(sortOption.rawValue)")
        ] {
            let text = try String(contentsOf: sources.appendingPathComponent(file), encoding: .utf8)
            XCTAssertFalse(text.contains(untranslated), "\(file): \(untranslated)")
        }
    }

    /// The list beside the songs: neither the song table nor the sidebar left of it.
    private func list(_ robot: MacRobot) -> NSTableView? {
        func left(_ table: NSTableView) -> CGFloat { table.convert(table.visibleRect, to: nil).minX }
        return robot.views(NSTableView.self).filter { !($0 is SonoKeepNSTableView) }.max { left($0) < left($1) }
    }

    private func artistFilter(_ robot: MacRobot) -> NSTextField? {
        robot.views(NSTextField.self).first {
            $0.isEditable && ($0.placeholderString ?? $0.placeholderAttributedString?.string ?? "").contains("Filter artists")
        }
    }

    /// The artist was shown at the right, but in the list he was somewhere far below.
    func testGoToArtistShowsTheArtistInTheList() async throws {
        let songs = (0..<300).map {
            Track(filePath: "/Music/\($0).flac", format: .flac, isLossless: true, title: "Song \($0)",
                  artists: [String(format: "Artist %03d", $0)], album: "Album \($0)")
        }
        let robot = try await MacRobot(tracks: songs) { $0.destination = .allTracks }
        defer { robot.close() }
        robot.state.goToArtist(named: "Artist 250")
        let isThere = await eventually {
            await robot.settle(0.05)
            guard let list = self.list(robot), list.numberOfRows >= 300, list.selectedRow >= 0 else { return false }
            return list.rows(in: list.visibleRect).contains(list.selectedRow)
        }
        XCTAssertTrue(isThere, "row \(list(robot)?.selectedRow ?? -2)")
    }

    /// With a name in the filter field, asking for another artist showed the first one the filter lets through.
    func testAnArtistTheFilterHidesIsShownWhenAskedFor() async throws {
        let songs = ["Miles Davis", "John Coltrane", "Bill Evans"].enumerated().map { number, artist in
            Track(filePath: "/Music/\(number).flac", format: .flac, isLossless: true, title: "Song by \(artist)", artists: [artist], album: "Album \(number)")
        }
        let robot = try await MacRobot(tracks: songs) { $0.destination = .artists }
        defer { robot.close() }
        await robot.click(try XCTUnwrap(artistFilter(robot)))
        let editor = try XCTUnwrap(robot.window.firstResponder as? NSTextView, robot.focus)
        editor.insertText("miles", replacementRange: editor.selectedRange())
        let isFiltered = await eventually { await robot.settle(0.05); return self.list(robot)?.numberOfRows == 1 }
        XCTAssertTrue(isFiltered)

        robot.state.pendingArtistName = "John Coltrane"
        let isShown = await eventually { await robot.settle(0.05); return self.list(robot)?.numberOfRows == 3 }
        XCTAssertTrue(isShown, "the filter is gone")
        XCTAssertEqual(artistFilter(robot)?.stringValue, "")
        XCTAssertEqual(robot.table?.numberOfRows, 1)
        XCTAssertEqual(list(robot)?.selectedRow, 1, "John Coltrane is between Bill Evans and Miles Davis")
    }

    /// A search that hides the open folder left the page on the first folder for good.
    func testTheFolderIsStillOpenAfterASearch() async throws {
        let songs = (0..<6).map {
            Track(filePath: "/Music/\($0 < 4 ? "Alpha" : "Beta")/\($0).flac", format: .flac, isLossless: true, title: "Song \($0)", artists: ["Artist"])
        }
        let robot = try await MacRobot(tracks: songs) { state in
            state.destination = .folders
            state.pendingFolderPath = "/Music/Beta"
        }
        defer { robot.close() }
        for (search, rows) in [("", 2), ("Song 1", 1), ("", 2)] {
            robot.state.searchQuery = search
            let isShown = await eventually { await robot.settle(0.05); return robot.table?.numberOfRows == rows }
            XCTAssertTrue(isShown, "\(search): \(robot.table?.numberOfRows ?? -1) songs, not \(rows)")
        }
    }

    /// A search without a result said "No Artists" and "No Classical Works Tagged", as if the library had none.
    func testPagesKnowThatTheSearchHidesTheSongs() async throws {
        let state = AppState(inMemory: true, launchOverrides: LaunchOverrides(suppressOnboarding: true))
        await state.ensureBootstrapped()
        for destination in [SidebarDestination.artists, .genres, .folders, .classical, .yearsAndDecades] {
            state.destination = destination
            XCTAssertFalse(state.searchHidesAllSongs, "an empty library, \(destination)")
        }
        try await state.database.upsertTracks([Track(filePath: "/Music/1.flac", format: .flac, title: "Song", artists: ["Björk"])])
        await state.reloadTracksFromDatabase()
        for destination in [SidebarDestination.artists, .genres, .folders, .classical, .yearsAndDecades] {
            state.destination = destination
            for (search, hides) in [("", false), ("bjork", false), ("zzzz", true)] {
                state.searchQuery = search
                await state.finishSearching()
                XCTAssertEqual(state.searchHidesAllSongs, hides, "\(destination) \(search)")
            }
        }
    }

    /// Songs of two artists, guests, compilations and songs without an artist all went to the first artist of the list.
    func testGoToArtistFindsTheArtist() {
        let entries = ["(Unknown Artist)", "Abba", "David Bowie", "Queen", "Santana feat. Rob Thomas"]
        for (asked, otherwise, expected) in [
            ("queen", "", "Queen"), ("Queen; David Bowie", "Queen", "Queen"), ("Unknown Artist", "", "(Unknown Artist)"),
            ("Santana", "Santana feat. Rob Thomas", "Santana feat. Rob Thomas"), ("Various Artists", "Abba", "Abba"),
            ("Nobody", "", nil)
        ] as [(String, String, String?)] {
            let names = ArtistsView.artistNames(for: asked, otherwise: otherwise)
            XCTAssertEqual(ArtistsView.entryName(for: names, among: entries), expected, asked)
        }
    }

    func testASongOfTwoArtistsGoesToTheFirstOfThem() async throws {
        let songs = [["Abba"], ["Queen", "David Bowie"], ["Zappa"]].enumerated().map { number, artists in
            Track(filePath: "/Music/\(number).flac", format: .flac, isLossless: true, title: "Song \(number)", artists: artists, album: "Album \(number)")
        }
        let robot = try await MacRobot(tracks: songs) { $0.destination = .allTracks }
        defer { robot.close() }
        robot.state.goToArtist(named: SongPlacesMenu.artist(of: songs[1]), otherwise: songs[1].primaryArtist)
        // Abba, David Bowie, Queen, Zappa
        let isThere = await eventually {
            await robot.settle(0.05)
            return self.list(robot)?.numberOfRows == 4 && self.list(robot)?.selectedRow == 2
        }
        XCTAssertTrue(isThere, "row \(list(robot)?.selectedRow ?? -2)")
    }

    /// With all music on a drive that is away, Home said "Preparing your local shelves…" for ever.
    func testHomeIsReadyWithAllMusicAway() async throws {
        let songs = MacRobot.songs(6, albums: 3).map { song in
            var song = song
            song.isOffline = true
            return song
        }
        let robot = try await MacRobot(tracks: songs) { $0.destination = .home }
        defer { robot.close() }
        XCTAssertEqual(robot.state.allTracks.count, 6)
        let isReady = await eventually {
            await robot.settle(0.05)
            return robot.views(NSProgressIndicator.self).allSatisfy(\.isHiddenOrHasHiddenAncestor)
        }
        XCTAssertTrue(isReady)
    }
}

import AppKit
import XCTest
import SonoKeepTestSupport
@testable import SonoKeepCore
@testable import SonoKeepUI

/// The song table and the album grid get the keyboard back from the search field and the command palette.
@MainActor
final class PageKeyboardTests: XCTestCase {
    private func open(_ page: SidebarDestination = .allTracks, songs: Int = 300) async throws -> MacRobot {
        try await MacRobot(tracks: MacRobot.songs(songs)) { $0.destination = page }
    }

    private func findSearch(_ robot: MacRobot) async {
        NotificationCenter.default.post(name: Notification.Name("audio.sonokeep.focusSearch"), object: nil,
                                        userInfo: ["stateID": ObjectIdentifier(robot.state)])
        await robot.settle(0.4)
        // A busy machine takes longer to build the page with the field.
        for _ in 0..<30 where !robot.isTyping { await robot.settle(0.1) }
        await robot.settle(0.2)
    }

    /// The page asks for the keyboard every tenth of a second, thirty times at most. A busy machine needs several turns
    /// before the grid is in the window, so a look after a fixed time can come too early.
    private func waitForTheKeyboard(_ robot: MacRobot) async {
        await eventually { await robot.settle(0.05); return !PageKeyboard.isFree(in: robot.window) }
    }

    /// With two pages of the music workspace open, ⌘F went back by one and the library stayed covered.
    func testSearchLeavesTheWholeMusicWorkspace() async throws {
        let robot = try await open()
        defer { robot.close() }
        robot.state.openMusic(.bench)
        robot.state.openMusic(.lines)
        XCTAssertEqual(robot.state.musicWorkspace.stack.count, 2)
        await robot.settle(0.3)
        await findSearch(robot)
        XCTAssertFalse(robot.state.showsMusicWorkspace)
        XCTAssertTrue(robot.isTyping, robot.focus)
    }

    func testEscInTheSearchGivesTheKeyboardBackToTheSongs() async throws {
        let robot = try await open()
        defer { robot.close() }
        await findSearch(robot)
        XCTAssertTrue(robot.isTyping, robot.focus)
        await robot.type("album 0003")
        XCTAssertEqual(robot.state.searchQuery, "album 0003")
        await robot.press("escape")
        await eventually { await robot.settle(0.05); return robot.window.firstResponder is SonoKeepNSTableView }
        await robot.settle(0.3)
        XCTAssertEqual(robot.state.searchQuery, "")
        XCTAssertTrue(robot.window.firstResponder is SonoKeepNSTableView, robot.focus)
        await robot.press("down")
        XCTAssertGreaterThanOrEqual(robot.table?.selectedRow ?? -1, 0)
    }

    func testReturnAndDownInTheSearchGoToTheFirstSongFound() async throws {
        for key in ["return", "down"] {
            let robot = try await open()
            defer { robot.close() }
            await findSearch(robot)
            await robot.type("album 0003")
            await robot.press(key)
            // The songs found arrive when the search is over, which takes longer on a busy machine.
            await eventually { await robot.settle(0.05); return robot.table?.selectedRow == 0 && robot.state.selectedTrackIDs.count == 1 }
            await robot.settle(0.3)
            XCTAssertEqual(robot.state.searchQuery, "album 0003", key)
            XCTAssertTrue(robot.window.firstResponder is SonoKeepNSTableView, "\(key): \(robot.focus)")
            XCTAssertEqual(robot.table?.selectedRow, 0, key)
            XCTAssertEqual(robot.state.selectedTrackIDs.count, 1, key)
        }
    }

    func testFindFromAnotherPageOpensTheSongsAndTheSearchField() async throws {
        for page in [SidebarDestination.artists, .inbox] {
            let robot = try await open(page)
            defer { robot.close() }
            await findSearch(robot)
            XCTAssertEqual(robot.state.destination, .allTracks)
            XCTAssertTrue(robot.isTyping, "\(page): \(robot.focus)")
            await robot.type("album 0003")
            XCTAssertEqual(robot.state.searchQuery, "album 0003", "\(page)")
        }
    }

    func testFindLeavesTheTheater() async throws {
        let robot = try await open()
        defer { robot.close() }
        robot.state.theaterPresented = true
        await robot.settle(0.5)
        await findSearch(robot)
        XCTAssertFalse(robot.state.theaterPresented)
        XCTAssertTrue(robot.isTyping, robot.focus)
    }

    /// It opened behind the theater, where nobody saw it, and Space did nothing until it was closed again.
    func testTheCommandPaletteLeavesTheTheater() async throws {
        let robot = try await open()
        defer { robot.close() }
        robot.state.theaterPresented = true
        await robot.settle(0.5)
        robot.state.isCommandPalettePresented = true
        await robot.settle(0.5)
        XCTAssertFalse(robot.state.theaterPresented)
        XCTAssertTrue(robot.state.isCommandPalettePresented)
    }

    func testClosingThePaletteGivesTheKeyboardBack() async throws {
        let robot = try await open()
        defer { robot.close() }
        robot.state.isCommandPalettePresented = true
        await robot.settle(0.6)
        XCTAssertTrue(robot.isTyping, robot.focus)
        await robot.press("escape")
        await robot.settle(0.5)
        XCTAssertFalse(robot.state.isCommandPalettePresented)
        XCTAssertTrue(robot.window.firstResponder is SonoKeepNSTableView, robot.focus)
    }

    func testThePaletteDoesNotTypeIntoTheSearchBelow() async throws {
        let robot = try await open()
        defer { robot.close() }
        await findSearch(robot)
        robot.state.isCommandPalettePresented = true
        await robot.settle(0.6)
        await robot.type("equalizer")
        XCTAssertEqual(robot.state.searchQuery, "")
        XCTAssertEqual(robot.typedText, "equalizer", robot.focus)
    }

    func testTypingANameFindsTheSong() async throws {
        let robot = try await open()
        defer { robot.close() }
        robot.state.sortSpec = TrackSortSpec(field: "title", ascending: true)
        await robot.settle(0.4)
        await robot.type("track 0012")
        await eventually { await robot.settle(0.05); return robot.table?.selectedRow == 120 }
        XCTAssertEqual(robot.table?.selectedRow, 120)
    }

    func testTypingANameFindsASongFarDownInALargeLibrary() async throws {
        let robot = try await open(songs: 12_000)
        defer { robot.close() }
        XCTAssertTrue(robot.state.isVirtualizedLibraryMode)
        robot.state.sortSpec = TrackSortSpec(field: "title", ascending: true)
        await robot.settle(0.6)
        await robot.type("track 1099")
        await eventually { await robot.settle(0.05); return robot.table?.selectedRow == 10_990 && robot.state.selectedTrackIDs.count == 1 }
        XCTAssertEqual(robot.table?.selectedRow, 10_990)
        XCTAssertEqual(robot.state.selectedTrackIDs.count, 1)
    }

    func testTheAlbumsAnswerTheArrowKeysAtOnce() async throws {
        let robot = try await open(.albums)
        defer { robot.close() }
        await waitForTheKeyboard(robot)
        XCTAssertFalse(PageKeyboard.isFree(in: robot.window), robot.focus)
        robot.state.isCommandPalettePresented = true
        await robot.settle(0.5)
        await robot.press("escape")
        await robot.settle(0.5)
        await waitForTheKeyboard(robot)
        XCTAssertFalse(PageKeyboard.isFree(in: robot.window), robot.focus)
        await robot.press("down")
        await robot.press("return")
        await robot.press("return")
        let plays = await eventually { !robot.state.queueTrackIDs.isEmpty }
        XCTAssertTrue(plays)
    }

    func testASpaceInsideATypedNameDoesNotStopTheMusic() {
        PageKeyboard.noteTyping("t")
        XCTAssertFalse(SKGlobalKeyMonitorPolicy.allowsSpacebarPlaybackToggle(firstResponder: NSTableView(), keyWindow: nil))
        RunLoop.main.run(until: Date().addingTimeInterval(0.9))
        XCTAssertTrue(SKGlobalKeyMonitorPolicy.allowsSpacebarPlaybackToggle(firstResponder: NSTableView(), keyWindow: nil))
    }
}

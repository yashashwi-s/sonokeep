import AppKit
import XCTest
import SonoKeepTestSupport
@testable import SonoKeepCore
@testable import SonoKeepUI

/// A large library does not keep its songs in memory. Whatever works on a few songs has to read them first.
@MainActor
final class LargeLibrarySheetTests: XCTestCase {
    func testAutoTagShowsTheSongsOfALargeLibrary() async throws {
        let songs = MacRobot.songs(30)
        let robot = try await MacRobot(tracks: []) { state in
            state.virtualizationThreshold = 10
            try? await state.database.upsertTracks(songs)
            await state.reloadTracksFromDatabase()
            state.destination = .allTracks
        }
        defer { robot.close() }
        XCTAssertTrue(robot.state.isVirtualizedLibraryMode)
        XCTAssertTrue(robot.state.tracksByID.isEmpty)
        robot.state.activeSheet = .autoTagTracks([songs[3].id, songs[4].id])
        await robot.settle(1.5)
        var views = [robot.window.attachedSheet?.contentView].compactMap { $0 }, hasSongPage = false
        while let view = views.popLast() {
            if view is NSSplitView { hasSongPage = true }
            views += view.subviews
        }
        XCTAssertTrue(hasSongPage, "The page for the chosen song, not “No Tracks Selected”")
        robot.state.activeSheet = nil
        await robot.settle(0.6)
    }
}

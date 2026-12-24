import AppKit
import XCTest
import SonoKeepTestSupport
@testable import SonoKeepCore
@testable import SonoKeepUI

/// A large library does not keep its songs in memory. Whatever works on a few songs has to read them first.
@MainActor
final class LargeLibrarySheetTests: XCTestCase {
    func testTheSidebarKnowsClassicalMusicAndTheInboxOfALargeLibrary() async throws {
        let state = AppState(inMemory: true)
        state.virtualizationThreshold = 10
        await state.ensureBootstrapped()
        let inbox = LibrarySource(name: "Inbox", rootPath: "/Volumes/Inbox", isInbox: true)
        try await state.database.upsertSource(inbox)
        state.sources = try await state.database.fetchSources()
        var songs = MacRobot.songs(30)
        songs[7].composers = ["Clara Schumann"]
        for index in 0..<24 { // two albums of twelve
            songs[index].sourceID = inbox.id
            songs[index].albumArtists = ["The Band"]
        }
        try await state.database.upsertTracks(songs)
        await state.reloadTracksFromDatabase()
        XCTAssertTrue(state.isVirtualizedLibraryMode)
        let isKnown = await eventually { state.hasClassicalTracks && state.inboxAlbumCount == 2 }
        XCTAssertTrue(isKnown, "\(state.sidebarFacts)")
        XCTAssertTrue(state.allTracks.isEmpty, "Nothing was loaded for this")
    }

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
        await robot.show()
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

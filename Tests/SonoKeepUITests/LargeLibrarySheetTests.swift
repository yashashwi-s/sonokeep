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

    func testASongOutsideTheSearchedPagePlaysItself() async throws {
        let state = AppState(inMemory: true)
        state.virtualizationThreshold = 10
        await state.ensureBootstrapped()
        var songs = MacRobot.songs(30)
        for index in songs.indices { songs[index].title = index < 5 ? "Harbour \(index)" : "Meadow \(index)" }
        try await state.database.upsertTracks(songs)
        await state.reloadTracksFromDatabase()
        state.searchQuery = "Harbour"
        await state.playTrack(songs[20], inContext: [])
        XCTAssertEqual(state.queueManager.queue, [songs[20].id])

        // The second window has its own search.
        let other = state.makeSecondaryBrowserState()
        other.searchQuery = "Meadow"
        await other.playTrack(songs[20], inContext: [])
        XCTAssertEqual(Set(other.queueManager.queue), Set(songs[5...].map(\.id)))
    }

    /// The empty page of the playlist before must not say "nothing here" about a page that is still being read.
    func testAPageThatIsStillReadIsNotCalledEmpty() async throws {
        for threshold in [10, 100_000] {
            let state = AppState(inMemory: true)
            state.virtualizationThreshold = threshold
            await state.ensureBootstrapped()
            let songs = MacRobot.songs(2_600)
            try await state.database.upsertTracks(songs)
            await state.reloadTracksFromDatabase()
            let empty = ManualPlaylist(name: "Empty"), full = ManualPlaylist(name: "Full", trackIDs: songs.map(\.id))
            state.manualPlaylists = [empty, full]

            state.destination = .manualPlaylist(empty.id)
            let emptyIsRead = await eventually { state.isListReady }
            XCTAssertTrue(emptyIsRead)
            XCTAssertEqual(state.effectiveDisplayedTrackCount, 0)

            state.destination = .manualPlaylist(full.id)
            XCTAssertFalse(state.isListReady, "Empty only because it is not read yet")
            let fullIsRead = await eventually { state.isListReady }
            XCTAssertTrue(fullIsRead)
            XCTAssertEqual(state.effectiveDisplayedTrackCount, songs.count)

            // These pages can share one list, which is then not read again.
            for page in [SidebarDestination.allTracks, .artists, .allTracks, .theater, .albums, .inbox] {
                state.destination = page
                if page == .albums { continue }
                let isRead = await eventually { state.isListReady }
                XCTAssertTrue(isRead, "\(page), threshold \(threshold)")
            }
        }
    }

    func testRecordsAndNotesFindTheirAlbumsInALargeLibrary() async throws {
        let state = AppState(inMemory: true)
        state.virtualizationThreshold = 10
        await state.ensureBootstrapped()
        var songs = MacRobot.songs(30)
        for index in 0..<4 {
            songs[index].album = index < 2 ? "Night Drive (Disc 1)" : "Night Drive (Disc 2)"
            songs[index].albumArtists = ["The Band"]
        }
        songs[4].album = "Night Drive Home"
        try await state.database.upsertTracks(songs)
        await state.reloadTracksFromDatabase()
        XCTAssertTrue(state.allTracks.isEmpty)

        let found = await state.songsOfAlbums(named: "Night Drive")
        XCTAssertEqual(Set(found.map(\.id)), Set(songs[0..<4].map(\.id)))

        let result = try await state.importDiscogsCollectionCSV("""
        Catalog#,Artist,Title,Label,Format,Rating,Released,release_id
        X 1,The Band,Night Drive,Own,"2xLP, Album",5,1980,77
        """)
        XCTAssertEqual(result.editions.count, 1)
        XCTAssertEqual(result.matches.count, 1)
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

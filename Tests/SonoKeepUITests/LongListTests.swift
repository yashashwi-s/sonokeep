import AppKit
import XCTest
import SonoKeepTestSupport
@testable import SonoKeepCore
@testable import SonoKeepUI

/// Long lists are sorted, kept and freed away from the main thread. What they show has to be the same as before.
@MainActor
final class LongListTests: XCTestCase {
    private func makeState(songs count: Int) async throws -> AppState {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("SonoKeepLongLists-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        let state = AppState(appDataDirectory: folder, inMemory: true, launchOverrides: LaunchOverrides(suppressOnboarding: true))
        await state.ensureBootstrapped()
        try await state.database.upsertTracks(MacRobot.songs(count))
        await state.reloadTracksFromDatabase()
        return state
    }

    func testALongListIsSortedLikeAShortOne() async {
        let songs = MacRobot.songs(3_000)
        let ordered = OrderedSongs()
        for (turn, spec) in [TrackSortSpec(field: "artist", ascending: true), TrackSortSpec(field: "title", ascending: false),
                             TrackSortSpec(field: "album", ascending: false)].enumerated() {
            let request = OrderedSongs.Request(revision: 1, count: songs.count, sort: spec, virtualTags: [])
            await ordered.order(songs, for: request)
            let expected = AppState.staticSortTracks(songs, by: spec, virtualTags: [])
            XCTAssertEqual(ordered.shown(songs, revision: 1).map(\.id), expected.map(\.id), "order \(turn)")
        }
        let other = MacRobot.songs(2_500)
        XCTAssertEqual(ordered.shown(other, revision: 2).map(\.id), other.map(\.id), "a new list shows at once, not the songs of the old one")
        ordered.close()
        XCTAssertEqual(ordered.shown(songs, revision: 1).map(\.id), songs.map(\.id))
    }

    /// Pages that show the whole library get their list back without a new sort, and never an old one.
    func testThePagesOfTheWholeLibraryGetTheirListBackAtOnce() async throws {
        let state = try await makeState(songs: 3_000)
        state.sortSpec = TrackSortSpec(field: "title", ascending: false)
        state.destination = .genres
        let isListed = await eventually { state.isListReady && state.displayedTracks.first?.title == "Track 02999" }
        XCTAssertTrue(isListed)
        let whole = state.displayedTracks.map(\.id)

        state.destination = .recentlyAdded
        await eventually { state.isListReady }
        state.destination = .artists
        XCTAssertTrue(state.isListReady, "the list is there without waiting")
        XCTAssertEqual(state.displayedTracks.map(\.id), whole)

        // An edit in between is not lost.
        state.destination = .recentlyAdded
        await eventually { state.isListReady }
        var changed = try XCTUnwrap(state.allTracks.first { $0.title == "Track 00007" })
        changed.title = "Zebra"
        try await state.database.upsertTracks([changed])
        state.applyUpsertedTracks([changed])
        state.destination = .artists
        let hasEdit = await eventually { state.isListReady && state.displayedTracks.first?.title == "Zebra" }
        XCTAssertTrue(hasEdit)
        XCTAssertEqual(state.displayedTracks.count, 3_000)

        // Neither is another order, nor a search.
        state.destination = .recentlyAdded
        await eventually { state.isListReady }
        state.sortSpec = TrackSortSpec(field: "title", ascending: true)
        state.destination = .folders
        let hasOrder = await eventually { state.isListReady && state.displayedTracks.first?.title == "Track 00000" }
        XCTAssertTrue(hasOrder)
        state.searchQuery = "Zebra"
        await state.finishSearching()
        let isFound = await eventually { state.displayedTracks.map(\.title) == ["Zebra"] }
        XCTAssertTrue(isFound)
        state.destination = .genres
        let staysFound = await eventually { state.isListReady && state.displayedTracks.map(\.title) == ["Zebra"] }
        XCTAssertTrue(staysFound)
    }

    /// The old order was still in the table when the click arrived, so the list followed the old first song to its new place.
    func testAClickOnAColumnStartsTheListAtTheTop() async throws {
        for page in [SidebarDestination.allTracks, .genres] {
            let robot = try await MacRobot(tracks: MacRobot.songs(3_000)) { state in
                state.sortSpec = TrackSortSpec(field: "title", ascending: true)
                state.destination = page
            }
            defer { robot.close() }
            let isFilled = await eventually {
                await robot.settle(0.05)
                return robot.table?.numberOfRows == 3_000
            }
            XCTAssertTrue(isFilled, "\(page)")
            XCTAssertTrue(firstRow(of: robot).contains("Track 00000"), "\(page): \(firstRow(of: robot))")

            // The page of genres can still be putting its songs together right after the start.
            await robot.settle(0.5)
            robot.state.sortSpec = TrackSortSpec(field: "title", ascending: false)
            let isTurned = await eventually {
                await robot.settle(0.05)
                return firstRow(of: robot).contains("Track 02999")
            }
            XCTAssertTrue(isTurned, "\(page): \(firstRow(of: robot))")
            await robot.settle(0.3)
            let table = try XCTUnwrap(robot.table)
            XCTAssertEqual(table.rows(in: table.visibleRect).location, 0, "\(page): the list starts at the top")
        }
    }

    /// A heart given between the click and the new order brought the old order once more, and the list followed its old first song to the end.
    func testTheOldOrderOnceMoreDoesNotMoveTheListToTheEnd() async throws {
        let state = AppState(inMemory: true, launchOverrides: LaunchOverrides(suppressOnboarding: true))
        await state.ensureBootstrapped()
        let table = SonoKeepNSTableView(frame: NSRect(x: 0, y: 0, width: 600, height: 300))
        let scroll = NSScrollView(frame: table.frame)
        scroll.documentView = table
        let coordinator = AppKitTrackTableRepresentable.Coordinator(appState: state)
        table.dataSource = coordinator
        table.delegate = coordinator
        coordinator.tableView = table
        func update(_ songs: [Track], revision: Int, ascending: Bool) {
            let order = TrackSortSpec(field: "title", ascending: ascending)
            coordinator.applyUpdate(
                tracks: songs, displayedTracksRevision: revision, isUsingAppStateDisplayedTracks: true, isVirtualizedMode: false,
                virtualizedRowCount: 0, virtualizedQueryRevision: 0, virtualizedQuery: "", virtualizedSourceID: nil,
                virtualizedSortSpec: order, columns: TableColumnConfig.defaults, sortSpec: order, groupByField: nil,
                destination: .allTracks, selectedTrackIDs: [], currentTrackID: nil, playbackStatus: .stopped, virtualTags: [],
                textSize: .standard, palette: SKTokens.palette(for: .studio), pendingRevealTrackID: nil, onRevealCompleted: nil
            )
            scroll.layoutSubtreeIfNeeded()
        }
        func topRow() -> Int { table.rows(in: table.visibleRect).location }
        var songs = MacRobot.songs(3_000)
        update(songs, revision: 1, ascending: true)
        update(songs, revision: 1, ascending: false)
        songs[0].isLoved = true
        update(songs, revision: 2, ascending: false)
        update(Array(songs.reversed()), revision: 3, ascending: false)
        XCTAssertEqual(topRow(), 0, "the list starts at the top")

        // Once the new order is there, a list somebody scrolled stays where it is.
        table.scrollRowToVisible(2_000)
        let place = topRow()
        XCTAssertGreaterThan(place, 1_000)
        update(Array(songs.reversed().dropLast()), revision: 4, ascending: false)
        XCTAssertEqual(topRow(), place)

        // Songs without a rating keep their order after a click on Rating. A song removed later must not move the list.
        let same = Array(songs.reversed().dropLast())
        update(same, revision: 4, ascending: true)
        update(same, revision: 5, ascending: true)
        table.scrollRowToVisible(2_000)
        let later = topRow()
        XCTAssertGreaterThan(later, 1_000)
        coordinator.now = { Date().addingTimeInterval(60) }
        update(Array(same.dropLast()), revision: 6, ascending: true)
        XCTAssertEqual(topRow(), later)
        withExtendedLifetime(scroll) {}
    }

    private func firstRow(of robot: MacRobot) -> String {
        guard let table = robot.table, table.numberOfRows > 0 else { return "" }
        var texts: [String] = []
        for column in 0..<table.numberOfColumns {
            guard let cell = table.view(atColumn: column, row: 0, makeIfNecessary: true) as? NSTableCellView else { continue }
            texts.append(cell.textField?.stringValue ?? "")
        }
        return texts.joined(separator: " ")
    }

    func testRememberedInksAndClustersAreTheSameAsNewOnes() {
        let inks = StudioInkCache()
        let sources: [StudioAccentSource] = [.system, .ink, .custom(hex: "#AA3300")] + StudioAccentPresetID.allCases.map(StudioAccentSource.preset)
        for _ in 0..<2 {
            for skin in StudioSkinID.allCases {
                for source in sources {
                    let expected = StudioColorResolver.resolve(skin: skin, isDark: true, accentSource: source, hostSystemAccentFallback: nil).accent
                    XCTAssertEqual(inks.roles(skin: skin, isDark: true, source: source, hostAccent: nil), expected)
                }
            }
        }

        let songs = MacRobot.songs(4)
        var byID = Dictionary(uniqueKeysWithValues: songs.map { ($0.id, $0) })
        let groups = [songs.prefix(2), songs.suffix(2)].map { pair in
            DuplicateGroup(method: .tags, matchKey: "", confidence: 1, trackIDs: pair.map(\.id), recommendedKeepTrackID: pair.first?.id ?? UUID(),
                           qualityScores: [:], reason: "")
        }
        let cache = DuplicateClusterCache()
        XCTAssertEqual(cache.clusters(for: groups, tracksByID: byID, revision: 1).count, 2)
        XCTAssertEqual(cache.clusters(for: Array(groups.prefix(1)), tracksByID: byID, revision: 1).count, 1, "another scan")
        byID[songs[0].id]?.title = "Renamed"
        let titles = cache.clusters(for: groups, tracksByID: byID, revision: 2).flatMap(\.copies).map(\.track.title)
        XCTAssertTrue(titles.contains("Renamed"), "an edit shows")
    }
}

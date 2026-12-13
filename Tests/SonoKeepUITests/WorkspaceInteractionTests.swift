import AppKit
import XCTest
@testable import SonoKeepCore
@testable import SonoKeepUI

@MainActor
final class WorkspaceInteractionTests: XCTestCase {
    func testSettingsSearchFindsRealSectionsAndRespectsDistribution() {
        let all = SettingsSearchResult.matches("  \n")
        XCTAssertEqual(all.map(\.pane), SettingsPane.allCases)
        XCTAssertTrue(all.allSatisfy { $0.section == nil })
        XCTAssertEqual(SettingsSearchResult.matches("READ only").first?.section, "File Safety & Tag Writing")
        XCTAssertEqual(SettingsSearchResult.matches("audio clip").first?.section, "ReplayGain & DSP")
        XCTAssertEqual(SettingsSearchResult.matches("colour").first?.section, "Accent Color")
        XCTAssertEqual(SettingsSearchResult.matches("appearance").first?.pane, .appearance)
        XCTAssertTrue(SettingsSearchResult.matches("nothing-should-match-this").isEmpty)
        for pane in SettingsPane.allCases {
            let titles = pane.searchSections.map(\.0)
            XCTAssertEqual(titles.count, Set(titles).count)
            for title in titles {
                XCTAssertTrue(SettingsSearchResult.matches(title).contains { $0.pane == pane })
            }
        }
        #if MAC_APP_STORE
        XCTAssertTrue(SettingsSearchResult.matches("FFmpeg").isEmpty)
        XCTAssertTrue(SettingsSearchResult.matches("Discord").isEmpty)
        #else
        XCTAssertEqual(SettingsSearchResult.matches("FFmpeg").first?.pane, .audio)
        #endif
    }

    func testVirtualSelectionResolvesInOrderAndRejectsStaleCommands() async throws {
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: scratch) }
        let state = AppState(appDataDirectory: scratch, inMemory: true,
                             launchOverrides: LaunchOverrides(suppressOnboarding: true))
        await state.bootstrap()
        state.virtualizationThreshold = 100
        state.sortSpec = TrackSortSpec(field: "title", ascending: true)
        let tracks = (0..<150).map { index in
            Track(filePath: "/Records/\(index).flac", isOffline: index == 68, format: .flac,
                  title: String(format: "Track %03d", index), artists: ["Artist"], album: "Album")
        }
        try await state.database.upsertTracks(tracks)
        await state.reloadTracksFromDatabase()
        await TestFixtures.waitUntil { state.virtualizedRowCount == tracks.count }
        XCTAssertTrue(state.isVirtualizedLibraryMode)
        XCTAssertEqual(state.virtualizedRowCount, tracks.count)

        let table = SonoKeepNSTableView(frame: NSRect(x: 0, y: 0, width: 600, height: 300))
        table.allowsMultipleSelection = true
        let scroll = NSScrollView(frame: table.frame)
        scroll.documentView = table
        let coordinator = AppKitTrackTableRepresentable.Coordinator(appState: state)
        table.dataSource = coordinator
        table.delegate = coordinator
        coordinator.tableView = table
        coordinator.applyUpdate(
            tracks: [], displayedTracksRevision: state.displayedTracksRevision,
            isUsingAppStateDisplayedTracks: true, isVirtualizedMode: true,
            virtualizedRowCount: state.virtualizedRowCount, virtualizedQueryRevision: state.virtualizedQueryRevision,
            virtualizedQuery: "", virtualizedSourceID: nil, virtualizedSortSpec: state.sortSpec,
            columns: TableColumnConfig.defaults, sortSpec: state.sortSpec, groupByField: nil,
            destination: .allTracks, selectedTrackIDs: [], currentTrackID: nil, playbackStatus: .stopped,
            virtualTags: [], textSize: .standard, palette: SKTokens.palette(for: .studio),
            pendingRevealTrackID: nil, onRevealCompleted: nil
        )
        let indexes = IndexSet([2, 68, 149])
        let expectedIDs = indexes.map { tracks[$0].id }
        table.selectRowIndexes(indexes, byExtendingSelection: false)
        XCTAssertTrue(coordinator.hasSelectedTracks)
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        coordinator.copySelectedTracksToPasteboard(board)
        var removalIDs: [UUID]?
        coordinator.withTableSelection(idsOnly: true) { ids, resolved in
            removalIDs = ids
            XCTAssertTrue(resolved.isEmpty, "Bulk removal should fetch identifiers only")
        }
        await TestFixtures.waitUntil { board.pasteboardItems?.count == indexes.count && removalIDs != nil }
        XCTAssertEqual(removalIDs, expectedIDs)
        let entries = try XCTUnwrap(board.pasteboardItems)
        XCTAssertEqual(entries.compactMap { $0.string(forType: .sonoKeepTrackID) }, expectedIDs.map(\.uuidString))
        XCTAssertEqual(entries.compactMap { $0.string(forType: .fileURL) }.count, 2)
        XCTAssertTrue(entries.first?.string(forType: .string)?.hasPrefix("Track 002\t") == true)

        var staleActionPerformed = false
        coordinator.withTableSelection { _, _ in staleActionPerformed = true }
        table.selectRowIndexes([1], byExtendingSelection: false)
        var singleTitle: String?
        coordinator.withTableSelection(idsOnly: true) { _, rows in singleTitle = rows.first?.title }
        await TestFixtures.waitUntil { singleTitle != nil }
        XCTAssertFalse(staleActionPerformed)
        XCTAssertEqual(singleTitle, tracks[1].title)
        withExtendedLifetime(scroll) {}
    }
}

import AppKit
import SwiftUI
import XCTest
import SonoKeepTestSupport
@testable import SonoKeepCore
@testable import SonoKeepUI

/// Regression and staleness checks for side panels, Play Queue table, Inspector, and workspace chrome optimizations.
@MainActor
final class PanelObservationSpeedTests: XCTestCase {
    private func visibleQueueTexts(in robot: MacRobot) -> [String] {
        guard let table = robot.views(NSTableView.self).max(by: { $0.numberOfRows < $1.numberOfRows }) else { return [] }
        let visible = table.rows(in: table.visibleRect)
        guard visible.length > 0 else { return [] }
        var texts: [String] = []
        for row in visible.location..<(visible.location + visible.length) {
            if let cell = table.view(atColumn: 0, row: row, makeIfNecessary: false) {
                let labels = allTextFields(in: cell).filter { !$0.isHidden }.map(\.stringValue)
                texts.append(labels.joined(separator: " | "))
            }
        }
        return texts
    }

    private func allTextFields(in view: NSView) -> [NSTextField] {
        guard !view.isHidden else { return [] }
        var result: [NSTextField] = []
        if let tf = view as? NSTextField { result.append(tf) }
        for sub in view.subviews { result.append(contentsOf: allTextFields(in: sub)) }
        return result
    }

    func testPlayQueueTableUpdatesAfterEditRemovalReorderStopAfterAndClear() async throws {
        let songs = MacRobot.songs(120)
        let robot = try await MacRobot(tracks: songs) { $0.destination = .allTracks }
        defer { robot.close() }
        let state = robot.state
        let isReady = await eventually { state.allTracks.count == songs.count }
        XCTAssertTrue(isReady)

        state.queueManager.replaceQueue(state.allTracks.map(\.id), startAt: 0, tracksByID: state.tracksByID)
        state.syncQueueSnapshot()
        state.destination = .playQueue
        await robot.settle(0.6)

        func queueTable() -> NSTableView? {
            robot.views(NSTableView.self).max { $0.numberOfRows < $1.numberOfRows }
        }

        XCTAssertEqual(queueTable()?.numberOfRows, 120)
        XCTAssertTrue(visibleQueueTexts(in: robot).contains { $0.contains("Track 00000") })

        // Metadata edit updates visible queue row without stale title.
        var edited = state.allTracks[0]
        edited.title = "Renamed Queue Opener"
        try await state.database.upsertTracks([edited])
        await state.reloadTracksFromDatabase()
        await robot.settle(0.4)
        XCTAssertTrue(
            visibleQueueTexts(in: robot).contains { $0.contains("Renamed Queue Opener") },
            "Queue table must reflect edited track title; got: \(visibleQueueTexts(in: robot).prefix(4))"
        )

        // Stop-after badge appears and clears cleanly.
        let secondID = state.queueTrackIDs[1]
        state.toggleStopAfterTrack(secondID)
        await robot.settle(0.3)
        XCTAssertTrue(visibleQueueTexts(in: robot).contains { $0.contains("STOP AFTER") })
        state.toggleStopAfterTrack(secondID)
        await robot.settle(0.3)
        XCTAssertFalse(visibleQueueTexts(in: robot).contains { $0.contains("STOP AFTER") })

        // Move and remove keep row count and order accurate.
        let movedID = state.queueTrackIDs[10]
        state.moveQueueItems(from: IndexSet(integer: 10), to: 0)
        await robot.settle(0.3)
        XCTAssertEqual(state.queueTrackIDs[0], movedID)
        XCTAssertEqual(queueTable()?.numberOfRows, 120)

        state.removeQueueItem(at: 0)
        await robot.settle(0.3)
        XCTAssertEqual(queueTable()?.numberOfRows, 119)

        // Clearing queue shows empty state cleanly.
        state.clearQueue()
        await robot.settle(0.3)
        XCTAssertTrue(state.queueTrackIDs.isEmpty)
        XCTAssertNil(robot.views(NSTableView.self).first { $0.numberOfRows > 0 })
    }

    func testPlayQueueContextMenuDisablesBoundaryMoveAndOfflineReveal() async throws {
        var songs = MacRobot.songs(3)
        songs[0].isOffline = true
        let robot = try await MacRobot(tracks: songs) { $0.destination = .allTracks }
        defer { robot.close() }
        let state = robot.state
        let isReady = await eventually { state.allTracks.count == 3 }
        XCTAssertTrue(isReady)

        state.queueManager.replaceQueue(state.allTracks.map(\.id), startAt: 0, tracksByID: state.tracksByID)
        state.syncQueueSnapshot()
        state.destination = .playQueue
        await robot.settle(0.6)

        let table = try XCTUnwrap(robot.views(NSTableView.self).max { $0.numberOfRows < $1.numberOfRows })
        let menu = try XCTUnwrap(table.menu)
        XCTAssertFalse(menu.autoenablesItems, "Queue context menu must respect explicit isEnabled flags")

        // Row 0 (first row, offline): Move Up disabled, Move Down enabled, Reveal in Finder disabled.
        table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
        menu.delegate?.menuNeedsUpdate?(menu)
        XCTAssertEqual(menu.item(withTitle: String(localized: "Move Up"))?.isEnabled, false)
        XCTAssertEqual(menu.item(withTitle: String(localized: "Move Down"))?.isEnabled, true)
        XCTAssertEqual(menu.item(withTitle: String(localized: "Reveal in Finder"))?.isEnabled, false)

        // Row 2 (last row, online): Move Up enabled, Move Down disabled, Reveal in Finder enabled.
        table.selectRowIndexes(IndexSet(integer: 2), byExtendingSelection: false)
        menu.delegate?.menuNeedsUpdate?(menu)
        XCTAssertEqual(menu.item(withTitle: String(localized: "Move Up"))?.isEnabled, true)
        XCTAssertEqual(menu.item(withTitle: String(localized: "Move Down"))?.isEnabled, false)
        XCTAssertEqual(menu.item(withTitle: String(localized: "Reveal in Finder"))?.isEnabled, true)
    }

    func testPlayQueueTableRefreshesWhenHydrationReplacesEntriesAtConstantCount() async throws {
        let songs = MacRobot.songs(20)
        let robot = try await MacRobot(tracks: songs) { $0.destination = .allTracks }
        defer { robot.close() }
        let state = robot.state
        let isReady = await eventually { state.allTracks.count == songs.count }
        XCTAssertTrue(isReady)

        // Simulate virtualized queue where queueTrackIDs holds an uncached track and queueTracksByID stays constant count.
        let uncachedTrack = Track(filePath: "/music/hydrated-late.flac", format: .flac, title: "Late Hydrated Gem", artists: ["Tester"])
        let placeholderTrack = Track(filePath: "/music/evicted.flac", format: .flac, title: "Evicted Song", artists: ["Other"])
        state.queueManager.replaceQueue([uncachedTrack.id, state.allTracks[1].id], startAt: 0, tracksByID: [:])
        state.syncQueueSnapshot()
        state.queueTracksByID = [placeholderTrack.id: placeholderTrack]
        state.destination = .playQueue
        await robot.settle(0.6)

        XCTAssertTrue(visibleQueueTexts(in: robot).contains { $0.contains("Unknown Track") })

        // Replace entry in queueTracksByID keeping count == 1 (exact eviction/cap condition).
        let revBefore = state.queueTracksHydrationRevision
        state.queueTracksByID = [uncachedTrack.id: uncachedTrack]
        XCTAssertGreaterThan(state.queueTracksHydrationRevision, revBefore)
        await robot.settle(0.4)

        XCTAssertTrue(
            visibleQueueTexts(in: robot).contains { $0.contains("Late Hydrated Gem") },
            "Visible queue row must refresh when hydrated entry replaces an evicted one at constant count"
        )
    }
}

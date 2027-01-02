import AppKit
import XCTest
import SonoKeepCore
@testable import SonoKeepUI

/// The song table keeps its rows and cells for a new order, a search or another look. What it shows must be the same as
/// in a table that made everything again.
@MainActor
final class TableReuseTests: XCTestCase {
    private func texts(_ table: SonoKeepNSTableView) -> [String] {
        let visible = table.rows(in: table.visibleRect)
        return (visible.location..<(visible.location + visible.length)).flatMap { row in
            (0..<table.numberOfColumns).map { column -> String in
                let cell = table.view(atColumn: column, row: row, makeIfNecessary: false) as? NSTableCellView
                let words = cell.map { fields(in: $0).map { "\($0.stringValue)|\($0.alignment.rawValue)|\($0.textColor?.description ?? "")|\($0.font?.description ?? "")" } } ?? ["none"]
                return "\(row).\(column) \(words.joined(separator: " "))"
            }
        }
    }

    private func fields(in view: NSView) -> [NSTextField] {
        view.subviews.flatMap { ($0 as? NSTextField).map { [$0] } ?? fields(in: $0) }
    }

    private func cells(_ table: SonoKeepNSTableView) -> Set<ObjectIdentifier> {
        var found = Set<ObjectIdentifier>()
        table.enumerateAvailableRowViews { row, _ in
            for column in 0..<row.numberOfColumns { if let cell = row.view(atColumn: column) as? NSView { found.insert(ObjectIdentifier(cell)) } }
        }
        return found
    }

    private func check(songs count: Int) async throws {
        var songs = MacRobot.songs(count)
        for index in songs.indices {
            songs[index].rating = (index % 6) * 20
            songs[index].isLoved = index % 5 == 0
        }
        let robot = try await MacRobot(tracks: songs) { $0.destination = .allTracks }
        defer { robot.close() }
        let state = robot.state
        await robot.settle(2)
        let table = try XCTUnwrap(robot.table)
        let chosen = try XCTUnwrap(state.displayedTracks.first { $0.title == "Track 00003" } ?? songs.first { $0.title == "Track 00003" })
        state.selectedTrackIDs = [chosen.id]
        state.currentTrack = chosen
        await robot.settle(0.6)

        let look = state.preferences.studioAppearance
        let steps: [(String, () -> Void)] = [
            ("artist", { state.sortSpec = TrackSortSpec(field: "artist", ascending: true) }),
            ("title down", { state.sortSpec = TrackSortSpec(field: "title", ascending: false) }),
            ("rating", { state.sortSpec = TrackSortSpec(field: "rating", ascending: false) }),
            ("title", { state.sortSpec = TrackSortSpec(field: "title", ascending: true) }),
            ("search", { state.searchQuery = "track 0000" }),
            ("search nothing", { state.searchQuery = "no such song" }),
            ("search off", { state.searchQuery = "" }),
            ("dark", { state.preferences.studioAppearance = StudioAppearancePreferences(skin: .graphite, scheme: .dark) }),
            ("light", { state.preferences.studioAppearance = look }),
            ("scrolled", { table.scrollRowToVisible(count / 2) }),
            ("scrolled, artist", { state.sortSpec = TrackSortSpec(field: "artist", ascending: true) }),
            ("title again", { state.sortSpec = TrackSortSpec(field: "title", ascending: true) })
        ]
        for (name, step) in steps {
            let before = cells(table)
            step()
            await robot.settle(1)
            let shown = texts(table)
            let after = cells(table)
            if !before.isEmpty, name != "search nothing", name != "search off", name != "scrolled" {
                XCTAssertGreaterThan(Double(after.intersection(before).count), Double(after.count) * 0.7, "\(name), \(count) songs: the cells were made again")
            }
            if name == "search nothing" { XCTAssertEqual(table.numberOfRows, 0) } else { XCTAssertGreaterThan(table.numberOfRows, 0, name) }
            if name == "title" || name == "title again" {
                XCTAssertTrue(shown.contains { $0.contains("Track 00000|") || $0.contains("Track 00001|") }, "\(name): \(shown.prefix(12))")
                let row = try XCTUnwrap(table.selectedRowIndexes.first, "\(name), \(count) songs: the selection is gone")
                XCTAssertEqual(row, 3, name)
                XCTAssertEqual(state.selectedTrackIDs, [chosen.id])
            }
            // Everything made again, without one old cell.
            let selected = table.selectedRowIndexes
            table.forgetSpareCells()
            table.reloadData(reusing: false)
            await robot.settle(0.3)
            XCTAssertEqual(shown, texts(table), "\(name), \(count) songs")
            // The comparison above took the selection away, not the step.
            table.selectRowIndexes(selected, byExtendingSelection: false)
            state.selectedTrackIDs = [chosen.id]
            await robot.settle(0.3)
        }
    }

    func testSmallLibraryShowsTheSameWithKeptRows() async throws { try await check(songs: 400) }
    func testLargeLibraryShowsTheSameWithKeptRows() async throws { try await check(songs: 20_000) }
}

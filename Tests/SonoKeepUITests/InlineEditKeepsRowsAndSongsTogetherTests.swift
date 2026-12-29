#if os(macOS)
import AppKit
import XCTest
@testable import SonoKeepCore
@testable import SonoKeepUI

/// Target: SonoKeepUITests. For number 80.
/// A song is added while a title is being edited in the list (10,000 songs or fewer). The table must draw all rows again
/// when the edit is saved, not only when it is cancelled. Otherwise a row shows one song and stands for another, and
/// Delete, Play or the next edit reaches the wrong one.
/// For `claude/neon-speed-wip-clicks`. On branches without `selectionRevision` delete that one line: the first two
/// assertions at the end still fail there, because the lost redraw is older.
@MainActor
final class InlineEditKeepsRowsAndSongsTogetherTests: XCTestCase {
    func testSavingAnEditAfterTheListChangedRedrawsTheTableAndKeepsTheSelectedSong() throws {
        _ = NSApplication.shared
        let state = AppState(inMemory: true, launchOverrides: LaunchOverrides(suppressOnboarding: true))
        let songs = (0..<5).map {
            Track(filePath: "/music/\($0).flac", format: .flac, title: "Song \($0)", album: "Album \($0)")
        }
        let added = Track(filePath: "/music/new.flac", format: .flac, title: "New song", album: "A new album")
        let edited = songs[2]
        state.selectedTrackIDs = [edited.id]

        let table = SonoKeepNSTableView(frame: NSRect(x: 0, y: 0, width: 900, height: 400))
        table.allowsMultipleSelection = true
        let scroll = NSScrollView(frame: table.frame)
        scroll.documentView = table
        let window = NSWindow(contentRect: scroll.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = scroll
        defer { window.close() }
        let coordinator = AppKitTrackTableRepresentable.Coordinator(appState: state)
        table.dataSource = coordinator
        table.delegate = coordinator
        coordinator.tableView = table

        func apply(_ tracks: [Track], revision: Int) {
            coordinator.applyUpdate(
                tracks: tracks,
                displayedTracksRevision: revision,
                isUsingAppStateDisplayedTracks: true,
                isVirtualizedMode: false,
                virtualizedRowCount: 0,
                virtualizedQueryRevision: 0,
                virtualizedQuery: "",
                virtualizedSourceID: nil,
                virtualizedSortSpec: state.sortSpec,
                columns: TableColumnConfig.defaults,
                sortSpec: state.sortSpec,
                groupByField: nil,
                destination: .allTracks,
                selectedTrackIDs: state.selectedTrackIDs,
                selectionRevision: state.selectionRevision,
                currentTrackID: nil,
                playbackStatus: .stopped,
                virtualTags: [],
                textSize: .standard,
                palette: SKTokens.palette(for: .studio),
                pendingRevealTrackID: nil,
                onRevealCompleted: nil
            )
        }

        apply(songs, revision: 1)
        XCTAssertEqual(table.numberOfRows, 5)
        XCTAssertEqual(table.selectedRowIndexes, IndexSet(integer: 2))

        coordinator.beginInlineEditForSelectedRow(preferredColumnID: "title")
        XCTAssertTrue(coordinator.isInlineEditing)
        let column = table.column(withIdentifier: NSUserInterfaceItemIdentifier("title"))
        let cell = try XCTUnwrap(table.view(atColumn: column, row: 2, makeIfNecessary: false))
        let field = try XCTUnwrap(cell.subviews.compactMap { $0 as? NSTextField }.first { $0.isEditable })

        // A scan adds a song that sorts above the edited one. The table waits for the end of the edit.
        apply([added] + songs, revision: 2)
        XCTAssertTrue(coordinator.isInlineEditing)

        // Return: the text changed, so the edit is saved.
        if let editor = field.currentEditor() { editor.string = "Corrected title" } else { field.stringValue = "Corrected title" }
        XCTAssertEqual(field.stringValue, "Corrected title", "Without a changed text the edit counts as cancelled and proves nothing")
        window.makeFirstResponder(table)
        if coordinator.isInlineEditing {
            field.stringValue = "Corrected title"
            coordinator.controlTextDidEndEditing(Notification(name: NSControl.textDidEndEditingNotification, object: field))
        }
        XCTAssertFalse(coordinator.isInlineEditing)

        // What the saved edit brings back. No `await` until the end, so nothing else runs in between.
        var saved = edited
        saved.title = "Corrected title"
        apply([added] + songs.map { $0.id == edited.id ? saved : $0 }, revision: 3)

        XCTAssertEqual(table.numberOfRows, 6, "The table still has the old number of rows: the last song cannot be reached")
        let firstRowTexts = table.view(atColumn: column, row: 0, makeIfNecessary: true)?
            .subviews.compactMap { ($0 as? NSTextField)?.stringValue } ?? []
        XCTAssertTrue(firstRowTexts.contains("New song"), "Row 0 stands for the new song but shows \(firstRowTexts)")
        XCTAssertEqual(
            coordinator.selectedTrackIDsInTable(), [edited.id],
            "The highlighted row stands for another song than the one that is selected"
        )
    }
}
#endif

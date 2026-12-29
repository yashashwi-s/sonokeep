#if os(macOS)
import AppKit
import SonoKeepTestSupport
import XCTest
@testable import SonoKeepCore
@testable import SonoKeepUI

/// Whatever is done to a row reaches the song that is written there, also in the moment when the list has changed and the
/// table does not show it yet.
@MainActor
final class SongRowsStandForTheirSongsTests: XCTestCase {
    @MainActor
    private final class Bench {
        let state: AppState
        let table = SonoKeepNSTableView(frame: NSRect(x: 0, y: 0, width: 900, height: 400))
        let scroll: NSScrollView
        let window: NSWindow
        let coordinator: AppKitTrackTableRepresentable.Coordinator

        init(state: AppState) {
            _ = NSApplication.shared
            self.state = state
            table.allowsMultipleSelection = true
            scroll = NSScrollView(frame: table.frame)
            scroll.documentView = table
            window = NSWindow(contentRect: scroll.frame, styleMask: [.titled], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = scroll
            let coordinator = AppKitTrackTableRepresentable.Coordinator(appState: state)
            self.coordinator = coordinator
            table.dataSource = coordinator
            table.delegate = coordinator
            coordinator.tableView = table
            table.isEditingInline = { [weak coordinator] in coordinator?.isInlineEditing ?? false }
        }

        /// What SwiftUI hands to the table. `revision` counts the changes of the list, `count` makes it a large library.
        func show(_ songs: [Track] = [], revision: Int, count: Int? = nil, marks: Int = 0) {
            coordinator.applyUpdate(
                tracks: songs, displayedTracksRevision: revision,
                isUsingAppStateDisplayedTracks: true, isVirtualizedMode: count != nil,
                virtualizedRowCount: count ?? 0, virtualizedQueryRevision: revision, virtualizedMarksRevision: marks,
                virtualizedQuery: "", virtualizedSourceID: nil, virtualizedSortSpec: state.sortSpec,
                columns: TableColumnConfig.defaults, sortSpec: state.sortSpec, groupByField: nil,
                destination: .allTracks, selectedTrackIDs: state.selectedTrackIDs, selectionRevision: state.selectionRevision,
                currentTrackID: nil, playbackStatus: .stopped, virtualTags: [], textSize: .standard,
                palette: SKTokens.palette(for: .studio), pendingRevealTrackID: nil, onRevealCompleted: nil
            )
        }

        func titleCell(_ row: Int) -> NSTableCellView? {
            let column = table.column(withIdentifier: NSUserInterfaceItemIdentifier("title"))
            return table.view(atColumn: column, row: row, makeIfNecessary: true) as? NSTableCellView
        }
    }

    private let byTitle = TrackSortSpec(field: "title", ascending: true)

    private func song(_ title: String) -> Track {
        Track(filePath: "/Records/\(title).flac", format: .flac, title: title, artists: ["Artist"], album: "Album")
    }

    /// 150 songs, read page by page like a library of more than 10,000.
    private func largeLibrary() async throws -> (bench: Bench, songs: [Track]) {
        let state = AppState(inMemory: true, launchOverrides: LaunchOverrides(suppressOnboarding: true))
        await state.ensureBootstrapped()
        state.virtualizationThreshold = 100
        state.sortSpec = byTitle
        let songs = (0..<150).map { song(String(format: "Track %03d", $0)) }
        try await state.database.upsertTracks(songs)
        await state.reloadTracksFromDatabase()
        let isRead = await eventually { state.virtualizedRowCount == songs.count }
        XCTAssertTrue(isRead)
        await state.filterTask?.value
        _ = try await state.virtualizedTrackStore.fetchPage(offset: 0, sort: byTitle)
        let bench = Bench(state: state)
        bench.show(revision: 1, count: songs.count)
        XCTAssertEqual(bench.titleCell(2)?.textField?.stringValue, "Track 002")
        XCTAssertEqual(bench.titleCell(4)?.textField?.stringValue, "Track 004")
        return (bench, songs)
    }

    /// A scan has found a song that comes first. The store knows, the table still shows the rows from before.
    private func addFirstSong(to bench: Bench) async throws {
        try await bench.state.database.upsertTracks([song("A new one")])
        bench.state.virtualizedTrackStore.invalidate()
        let first = try await bench.state.virtualizedTrackStore.fetchPage(offset: 0, limit: 1, sort: byTitle)
        XCTAssertEqual(first.first?.title, "A new one")
    }

    func testAClickSelectsTheSongThatIsWrittenThereWhileTheListIsReadAgain() async throws {
        let (bench, songs) = try await largeLibrary()
        defer { bench.window.close() }
        try await addFirstSong(to: bench)

        bench.table.selectRowIndexes(IndexSet(integer: 2), byExtendingSelection: false)
        XCTAssertEqual(bench.state.selectedTrackIDs, [songs[2].id], "The row said Track 002")
        bench.table.selectRowIndexes(IndexSet([2, 4]), byExtendingSelection: false)
        XCTAssertEqual(bench.state.selectedTrackIDs, [songs[2].id, songs[4].id])

        // The table gets the new list: the same songs are highlighted, one row further down.
        bench.show(revision: 2, count: songs.count + 1)
        let isHighlighted = await eventually { bench.table.selectedRowIndexes == IndexSet([3, 5]) }
        XCTAssertTrue(isHighlighted, "\(Array(bench.table.selectedRowIndexes))")
        XCTAssertEqual(bench.state.selectedTrackIDs, [songs[2].id, songs[4].id])
    }

    /// Of a large library only the rows around the visible ones are in memory. Return did nothing after scrolling far away.
    func testReturnPlaysTheSelectedSongWhenItsRowIsNoLongerInMemory() async throws {
        let (bench, songs) = try await largeLibrary()
        defer { bench.window.close() }
        bench.table.selectRowIndexes(IndexSet(integer: 2), byExtendingSelection: false)
        bench.table.onReload?()
        bench.state.virtualizedTrackStore.invalidate()

        bench.coordinator.playSelectedRow()
        await bench.coordinator.pendingPlayTask?.value
        XCTAssertEqual(bench.state.queueTrackIDs, songs.map(\.id))
        XCTAssertEqual(bench.state.queueManager.currentTrackID, songs[2].id)
    }

    /// Dragging the first row makes the table look at it last. Its heart was then missing until the list was scrolled.
    func testAHeartShowsInTheRowLookedAtLast() async throws {
        let (bench, songs) = try await largeLibrary()
        defer { bench.window.close() }
        XCTAssertEqual(bench.titleCell(0)?.imageView?.isHidden, true)
        XCTAssertNotNil(bench.coordinator.tableView(bench.table, pasteboardWriterForRow: 0))
        var loved = songs[0]
        loved.isLoved = true
        bench.state.virtualizedTrackStore.updateListeningMarks(of: [loved], saved: false)
        bench.show(revision: 1, count: songs.count, marks: 1)
        XCTAssertEqual(bench.titleCell(0)?.imageView?.isHidden, false)
    }

    func testAnEditThatIsLeftUnchangedKeepsTheHighlightOnItsSong() async throws {
        let (bench, songs) = try await largeLibrary()
        defer { bench.window.close() }
        bench.table.selectRowIndexes(IndexSet(integer: 2), byExtendingSelection: false)
        bench.coordinator.beginInlineEditForSelectedRow(preferredColumnID: "title")
        let isEditing = await eventually { bench.coordinator.isInlineEditing }
        XCTAssertTrue(isEditing)
        let field = try XCTUnwrap(bench.titleCell(2)?.textField)

        try await addFirstSong(to: bench)
        bench.show(revision: 2, count: songs.count + 1)
        XCTAssertTrue(bench.coordinator.isInlineEditing, "The field stays while somebody types")

        bench.window.makeFirstResponder(bench.table)
        if bench.coordinator.isInlineEditing {
            bench.coordinator.controlTextDidEndEditing(Notification(name: NSControl.textDidEndEditingNotification, object: field))
        }
        // Without another update from outside.
        let isHighlighted = await eventually { bench.table.selectedRowIndexes == IndexSet(integer: 3) }
        XCTAssertTrue(isHighlighted, "\(Array(bench.table.selectedRowIndexes))")
        XCTAssertEqual(bench.state.selectedTrackIDs, [songs[2].id])
    }

    func testARightClickDuringAnEditMeansTheSongUnderThePointer() throws {
        let state = AppState(inMemory: true, launchOverrides: LaunchOverrides(suppressOnboarding: true))
        let bench = Bench(state: state)
        defer { bench.window.close() }
        let songs = (0..<5).map { song("Song \($0)") }
        state.selectedTrackIDs = [songs[2].id]
        bench.show(songs, revision: 1)
        bench.coordinator.beginInlineEditForSelectedRow(preferredColumnID: "title")
        let field = try XCTUnwrap(bench.titleCell(2)?.textField)
        try XCTSkipIf(field.currentEditor() == nil, "This window gives the keyboard to nobody")

        let changed = [song("A new one")] + songs
        bench.show(changed, revision: 2)
        let point = NSPoint(x: 40, y: bench.table.rect(ofRow: 0).midY)
        let click = try XCTUnwrap(NSEvent.mouseEvent(
            with: .rightMouseDown, location: bench.table.convert(point, to: nil), modifierFlags: [], timestamp: 0,
            windowNumber: bench.window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 0
        ))
        _ = bench.table.menu(for: click)

        XCTAssertFalse(bench.coordinator.isInlineEditing)
        XCTAssertEqual(bench.table.selectedRowIndexes, IndexSet(integer: 0))
        XCTAssertEqual(bench.titleCell(0)?.textField?.stringValue, "A new one")
        XCTAssertEqual(bench.coordinator.selectedTrackIDsInTable(), [changed[0].id])
    }

    func testTheSecondCopyInAPlaylistPlaysOnFromItsOwnPlace() async throws {
        let state = AppState(inMemory: true, launchOverrides: LaunchOverrides(suppressOnboarding: true))
        await state.ensureBootstrapped()
        let (a, b, c) = (song("A"), song("B"), song("C"))
        var away = song("Away")
        away.isOffline = true
        try await state.database.upsertTracks([a, b, c, away])
        await state.reloadTracksFromDatabase()
        let playlist = [a, away, b, a, c]

        state.updatePlaybackGestures { $0.doubleClickAction = .playFromHere }
        await state.handleTrackDoubleClick(a, inContext: playlist, at: 3)
        XCTAssertEqual(state.queueManager.currentTrackID, a.id)
        XCTAssertEqual(state.queueManager.upcomingTrackIDs, [c.id])
        await state.playTrack(a, inContext: playlist)
        XCTAssertEqual(state.queueManager.upcomingTrackIDs, [b.id, a.id, c.id])
    }

    /// Sorted by title, grouped by album: what follows a song is the next row, not the next title of the library.
    func testGroupsPlayInTheOrderOfTheRows() {
        var songs = ["A", "B", "C", "D"].map { song($0) }
        for (index, album) in ["One", "Two", "One", "Two"].enumerated() { songs[index].album = album }
        let rows = SongTableRows(tracks: songs, groupedBy: "album")
        XCTAssertNil(rows.songs(playingFrom: 0), "A header")
        XCTAssertNil(rows.songs(playingFrom: 6))
        let picked = rows.songs(playingFrom: 2)
        XCTAssertEqual(picked?.songs.map(\.title), ["A", "C", "B", "D"])
        XCTAssertEqual(picked?.place, 1)
        XCTAssertEqual(rows.songs(playingFrom: 5)?.place, 3)

        let plain = SongTableRows(tracks: songs).songs(playingFrom: 2)
        XCTAssertEqual(plain?.songs.map(\.title), ["A", "B", "C", "D"])
        XCTAssertEqual(plain?.place, 2)
    }
}
#endif

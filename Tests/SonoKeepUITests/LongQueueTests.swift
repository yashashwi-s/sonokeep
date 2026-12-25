import AppKit
import Combine
import SwiftUI
import XCTest
import SonoKeepTestSupport
@testable import SonoKeepCore
@testable import SonoKeepUI

/// The queue page with very many songs.
@MainActor
final class LongQueueTests: XCTestCase {
    private func songs(_ count: Int) -> [Track] {
        MacRobot.songs(count).enumerated().map { place, song in
            var song = song
            song.durationSeconds = Double(place % 7 + 1)
            return song
        }
    }

    private func byID(_ songs: [Track]) -> [UUID: Track] { Dictionary(uniqueKeysWithValues: songs.map { ($0.id, $0) }) }

    // MARK: - Rows

    func testRowsKeepTheirIdentity() {
        let a = UUID(), b = UUID(), c = UUID(), d = UUID()
        let first = QueueRow.rows(for: [a, b, c, b], keeping: [])
        XCTAssertEqual(first.map(\.trackID), [a, b, c, b])
        XCTAssertEqual(first.map(\.index), [0, 1, 2, 3])
        XCTAssertEqual(Set(first.map(\.id)).count, 4, "the same song twice is two rows")
        XCTAssertEqual(QueueRow.rows(for: [a, b, c, b], keeping: first), first)

        let removed = QueueRow.rows(for: [a, c, b], keeping: first)
        XCTAssertEqual(removed.map(\.id), [first[0].id, first[2].id, first[3].id], "the row that was removed is gone, not its twin")
        XCTAssertEqual(removed.map(\.index), [0, 1, 2])

        let added = QueueRow.rows(for: [a, d, c, b], keeping: removed)
        XCTAssertEqual([added[0], added[2], added[3]].map(\.id), removed.map(\.id))
        XCTAssertFalse(removed.map(\.id).contains(added[1].id))

        let turned = QueueRow.rows(for: [b, c, b, a], keeping: first)
        XCTAssertEqual(turned.map(\.trackID), [b, c, b, a])
        XCTAssertEqual(turned.map(\.index), [0, 1, 2, 3])
        XCTAssertEqual(turned.map(\.id), [first[1].id, first[2].id, first[3].id, first[0].id])
        XCTAssertTrue(QueueRow.rows(for: [], keeping: first).isEmpty)
    }

    // MARK: - Length

    func testTheLengthOfALongQueueIsAddedUpElsewhere() async throws {
        let songs = songs(3_000), database = try LibraryDatabase(inMemory: true)
        try await database.upsertTracks(songs)
        let all = songs.reduce(0) { $0 + $1.durationSeconds }
        // A very large library has only a part of its songs in memory.
        let loaded = [byID(Array(songs.prefix(1_000)))]
        let length = QueueLength()
        var shown: [Double?] = []
        let watching = length.$seconds.dropFirst().sink { shown.append($0) }
        defer { watching.cancel() }
        var ids = songs.map(\.id)

        length.count(ids, loaded: loaded, database: database)
        XCTAssertNil(length.seconds, "a length that leaves songs out must not be shown")
        XCTAssertEqual(length.songsReadOnMainThread, 0)
        // More songs came into memory: nothing starts again.
        length.count(ids, loaded: [byID(Array(songs.prefix(1_500)))], database: database)
        let isThere = await eventually { length.seconds != nil }
        XCTAssertTrue(isThere)
        XCTAssertEqual(shown, [all])

        // One song less and the same songs in another order need no second count.
        let gone = ids.remove(at: 2_500)
        let less = all - (songs.first { $0.id == gone }?.durationSeconds ?? 0)
        length.count(ids, loaded: loaded, database: database)
        XCTAssertEqual(length.seconds, less)
        ids.shuffle()
        length.count(ids, loaded: loaded, database: database)
        XCTAssertEqual(length.seconds, less)
        XCTAssertLessThan(length.songsReadOnMainThread, 10)
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertEqual(length.seconds, less)

        // The same song twice counts twice.
        ids.append(ids[0])
        let twice = less + (songs.first { $0.id == ids[0] }?.durationSeconds ?? 0)
        length.count(ids, loaded: loaded, database: database)
        XCTAssertEqual(length.seconds, twice)
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertEqual(length.seconds, twice)
    }

    func testAShortQueueShowsItsLengthAtOnce() throws {
        let songs = songs(20), length = QueueLength()
        length.count(songs.map(\.id), loaded: [byID(songs)], database: try LibraryDatabase(inMemory: true))
        XCTAssertEqual(length.seconds, songs.reduce(0) { $0 + $1.durationSeconds })
    }

    func testAnEditedLengthIsCountedAgain() async throws {
        var songs = songs(2_500)
        let database = try LibraryDatabase(inMemory: true), length = QueueLength(), ids = songs.map(\.id)
        length.count(ids, loaded: [byID(songs)], database: database)
        _ = await eventually { length.seconds != nil }
        let before = try XCTUnwrap(length.seconds)
        songs[7].durationSeconds += 100
        length.count(ids, loaded: [byID(songs)], database: database, songsChanged: true)
        XCTAssertEqual(length.seconds, before, "the old length stays until the new one is there")
        let isNew = await eventually { length.seconds == before + 100 }
        XCTAssertTrue(isNew)
    }

    func testTheLibraryKnowsLengthsOfCueSongs() async throws {
        var songs = songs(3)
        songs[1].cueStartSeconds = 10
        songs[1].cueEndSeconds = 25
        let database = try LibraryDatabase(inMemory: true)
        try await database.upsertTracks(songs)
        let lengths = try await database.trackLengths(of: Set(songs.map(\.id) + [UUID()]))
        XCTAssertEqual(lengths, Dictionary(uniqueKeysWithValues: songs.map { ($0.id, $0.effectiveDurationSeconds) }))
        XCTAssertEqual(lengths[songs[1].id], 15)
    }

    // MARK: - The page

    func testRemovingUndoAndMovingInALongQueue() async throws {
        let robot = try await MacRobot(tracks: songs(2_600)) { $0.destination = .allTracks }
        defer { robot.close() }
        let state = robot.state
        let undo = UndoManager()
        state.undoManager = undo
        let isRead = await eventually { state.allTracks.count == 2_600 }
        XCTAssertTrue(isRead)
        state.queueManager.replaceQueue(state.allTracks.map(\.id), startAt: 0, tracksByID: state.tracksByID)
        state.syncQueueSnapshot()
        let before = state.queueTrackIDs
        state.destination = .playQueue
        await robot.settle(1)
        func list() -> NSTableView? { robot.views(NSTableView.self).max { $0.numberOfRows < $1.numberOfRows } }
        XCTAssertGreaterThanOrEqual(list()?.numberOfRows ?? 0, 2_600)

        state.removeQueueItem(at: 1)
        await robot.settle(0.5)
        XCTAssertEqual(state.queueTrackIDs, Array(before.prefix(1)) + Array(before.dropFirst(2)))
        let shorter = list()?.numberOfRows ?? 0
        _ = await state.undoQueueMutation()
        let isBack = await eventually { await robot.settle(0.05); return state.queueTrackIDs == before }
        XCTAssertTrue(isBack)
        XCTAssertEqual(list()?.numberOfRows, shorter + 1)

        state.moveQueueItems(from: IndexSet(integer: 2_000), to: 3)
        await robot.settle(0.5)
        XCTAssertEqual(state.queueTrackIDs[3], before[2_000])
        XCTAssertEqual(list()?.numberOfRows, shorter + 1)
    }

    // MARK: - What the list itself costs

    /// Prints what macOS takes to open and to close a list with 50,000 rows without anything of the app in it, and the same
    /// with the parts of the queue's rows that concern every row. Nothing is asserted: it says where the time goes.
    func testWhatAListOfFiftyThousandRowsCosts() async throws {
        let rows = QueueRow.rows(for: (0..<50_000).map { _ in UUID() }, keeping: [])
        for kind in ListCost.Kind.allCases {
            let shown = ListCost.Shown()
            let host = NSHostingView(rootView: ListCost(shown: shown, rows: rows, kind: kind))
            host.frame = NSRect(x: 0, y: 0, width: 800, height: 700)
            let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = host
            func time(_ isOpen: Bool) async -> Int {
                let start = CFAbsoluteTimeGetCurrent()
                shown.isOpen = isOpen
                // SwiftUI does the work in its next turns of the main thread.
                for _ in 0..<5 {
                    host.layoutSubtreeIfNeeded()
                    window.displayIfNeeded()
                    await Task.yield()
                }
                return Int((CFAbsoluteTimeGetCurrent() - start) * 1_000)
            }
            _ = await time(false)
            var opened: [Int] = [], closed: [Int] = []
            for _ in 0..<3 {
                opened.append(await time(true))
                closed.append(await time(false))
            }
            print("zprobe: error: list 50000 \(kind.rawValue): open \(opened), close \(closed) ms")
            window.contentView = nil
            window.close()
        }
    }
}

private struct ListCost: View {
    enum Kind: String, CaseIterable { case plain, tag, selection, selectionAndTag, move }

    @MainActor final class Shown: ObservableObject { @Published var isOpen = false }

    @ObservedObject var shown: Shown
    let rows: [QueueRow]
    let kind: Kind
    @State private var selected: UUID?

    var body: some View {
        if shown.isOpen {
            switch kind {
            case .plain: List { ForEach(rows) { Text(verbatim: "\($0.index)") } }
            case .tag: List { ForEach(rows) { Text(verbatim: "\($0.index)").tag($0.id) } }
            case .selection: List(selection: $selected) { ForEach(rows) { Text(verbatim: "\($0.index)") } }
            case .selectionAndTag: List(selection: $selected) { ForEach(rows) { Text(verbatim: "\($0.index)").tag($0.id) } }
            case .move: List { ForEach(rows) { Text(verbatim: "\($0.index)") }.onMove { _, _ in } }
            }
        } else {
            Color.clear
        }
    }
}

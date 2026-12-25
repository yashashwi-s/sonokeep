import XCTest
import SonoKeepTestSupport
@testable import SonoKeepCore
@testable import SonoKeepUI

/// Every step of the queue in Edit > Undo does what it says, also with two windows and in a large library.
@MainActor
final class QueueUndoWithTwoWindowsTests: XCTestCase {
    private var songs: [Track] = []
    private var undoManagers: [UndoManager] = []

    /// Files that do not exist, so nothing is heard.
    private func makeState(songs count: Int = 6, large: Bool = false) async throws -> AppState {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("SonoKeepQueueUndo-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        let state = AppState(appDataDirectory: folder, inMemory: true, launchOverrides: LaunchOverrides(suppressOnboarding: true))
        await state.ensureBootstrapped()
        songs = MacRobot.songs(count)
        try await state.database.upsertTracks(songs)
        if large { state.virtualizationThreshold = 1 }
        await state.reloadTracksFromDatabase()
        XCTAssertEqual(state.isVirtualizedLibraryMode, large)
        undoManagers = (0..<2).map { _ in
            let manager = UndoManager()
            manager.groupsByEvent = false
            return manager
        }
        return state
    }

    private func order(_ state: AppState) -> [Int] {
        state.queueManager.queue.compactMap { id in songs.firstIndex { $0.id == id } }
    }

    /// Does something in one of the two windows. The window in front has the undo manager that gets the step.
    private func inWindow(_ number: Int, _ state: AppState, _ action: () -> Void) {
        state.undoManager = undoManagers[number]
        undoManagers[number].beginUndoGrouping()
        action()
        undoManagers[number].endUndoGrouping()
    }

    private func assertQueue(_ expected: [Int], _ state: AppState, line: UInt = #line) async {
        await eventually(within: 3) { self.order(state) == expected }
        XCTAssertEqual(order(state), expected, line: line)
    }

    func testEachWindowTakesBackItsOwnEdit() async throws {
        let state = try await makeState()
        state.queueManager.replaceQueue([songs[0].id, songs[1].id], startAt: 0)
        state.syncQueueSnapshot()
        inWindow(0, state) { state.playNext([self.songs[2]]) }
        inWindow(1, state) { state.playNext([self.songs[3]]) }
        await assertQueue([0, 3, 2, 1], state)

        undoManagers[0].undo()
        await assertQueue([0, 3, 1], state)
        XCTAssertEqual(state.queueManager.currentIndex, 0)
        undoManagers[1].undo()
        await assertQueue([0, 1], state)
        undoManagers[0].redo()
        await assertQueue([0, 2, 1], state)
        undoManagers[1].redo()
        XCTAssertFalse(undoManagers[1].canRedo)
        await eventually(within: 3) { self.order(state).count == 4 }
        XCTAssertEqual(Set(order(state)), [0, 1, 2, 3])
    }

    func testNoDeadStepsStayBehind() async throws {
        let state = try await makeState()
        state.queueManager.replaceQueue([songs[0].id, songs[1].id], startAt: 0)
        state.syncQueueSnapshot()
        inWindow(0, state) { state.appendToQueue([self.songs[2]]) }
        inWindow(1, state) { state.appendToQueue([self.songs[3]]) }
        XCTAssertTrue(undoManagers[0].canUndo)
        state.clearQueueUndoHistory()
        XCTAssertFalse(undoManagers[0].canUndo, "This step would do nothing")
        XCTAssertFalse(undoManagers[1].canUndo)

        // More edits than are kept, each in an event of its own, as by hand.
        let byHand = UndoManager()
        state.undoManager = byHand
        for _ in 0..<22 {
            state.appendToQueue([songs[4]])
            try await Task.sleep(for: .milliseconds(20))
        }
        for _ in 0..<20 {
            XCTAssertTrue(byHand.canUndo)
            byHand.undo()
            try await Task.sleep(for: .milliseconds(20))
        }
        await eventually(within: 3) { self.order(state).count == 6 }
        XCTAssertEqual(order(state).count, 6)
        XCTAssertFalse(byHand.canUndo)
    }

    func testADoubleClickInALargeLibraryCanBeTakenBack() async throws {
        let state = try await makeState(songs: 6, large: true)
        let made = [songs[4].id, songs[2].id]
        state.queueManager.replaceQueue(made, startAt: 0)
        state.syncQueueSnapshot()
        state.undoManager = undoManagers[0]
        undoManagers[0].beginUndoGrouping()
        await state.playTrackFromVirtualizedTable(
            id: songs[0].id, sort: state.virtualizedActiveSortSpec, query: "", sourceID: nil
        )
        undoManagers[0].endUndoGrouping()
        XCTAssertEqual(state.queueManager.queue.count, 6)
        XCTAssertNotNil(state.lastReplacedQueueSnapshot, "The message with its Undo button")
        XCTAssertTrue(undoManagers[0].canUndo)
        undoManagers[0].undo()
        let isBack = await eventually(within: 3) { state.queueManager.queue == made }
        XCTAssertTrue(isBack)
    }

    func testThePlayingSongIsFoundAgain() {
        let (a, b, c) = (UUID(), UUID(), UUID())
        XCTAssertEqual(AppState.place(of: 2, in: [a, b, c], after: [a, c]), 1)
        XCTAssertEqual(AppState.place(of: 1, in: [a, b, c], after: [a, c]), 0, "It left the queue: the one before it")
        XCTAssertEqual(AppState.place(of: 0, in: [b, c], after: [c]), 0)
        XCTAssertEqual(AppState.place(of: 2, in: [a, b, a], after: [c, a, a]), 2, "The same copy")
        XCTAssertNil(AppState.place(of: 0, in: [a], after: []))
    }
}

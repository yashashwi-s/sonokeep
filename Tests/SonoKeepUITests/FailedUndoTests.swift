import XCTest
import SonoKeepTestSupport
@testable import SonoKeepCore
@testable import SonoKeepUI

/// Undoing a tag edit fails while the song's drive is away. That used to throw away the whole undo history.
@MainActor
final class FailedUndoTests: XCTestCase {
    private func pause() async { try? await Task.sleep(for: .milliseconds(150)) }

    /// One older step, then a tag edit in a file that is not there.
    private func edited(_ policy: TagWritePolicy) async throws -> (AppState, UndoManager, () -> Bool) {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("SonoKeepFailedUndo-\(UUID().uuidString)", isDirectory: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        let state = AppState(appDataDirectory: folder, inMemory: true, launchOverrides: LaunchOverrides(suppressOnboarding: true))
        await state.ensureBootstrapped()
        state.preferences.tagWritePolicy = policy
        let old = Track(filePath: "/Volumes/Away/song.flac", format: .flac, isLossless: true, title: "Before", artists: ["Artist"])
        var new = old
        new.title = "After"
        try await state.database.upsertTracks([new])
        await state.reloadTracksFromDatabase()

        let undoManager = UndoManager()
        final class Older: NSObject { var isUndone = false }
        let older = Older()
        undoManager.registerUndo(withTarget: older) { $0.isUndone = true }
        undoManager.setActionName("Older Step")
        await pause()
        let id = UUID()
        let transaction = TagEditTransaction(
            id: id, operationName: "Edit Tags",
            snapshots: [TagSnapshot(transactionID: id, trackID: old.id, filePath: old.filePath, operationName: "Edit Tags", previousTrack: old)]
        )
        state.registerTagCommitUndo(transaction: transaction, redoTracks: [new], operationName: "Edit Tags", artworkEdits: [:], on: undoManager)
        await pause()
        return (state, undoManager, { older.isUndone })
    }

    private func check(_ policy: TagWritePolicy) async throws {
        let (state, undoManager, olderIsUndone) = try await edited(policy)
        XCTAssertEqual(undoManager.undoActionName, "Edit Tags")
        for turn in 1...2 {
            undoManager.undo()
            let offered = await eventually { undoManager.canUndo && !undoManager.canRedo && undoManager.undoActionName == "Edit Tags" }
            XCTAssertTrue(offered, "try \(turn): the undo is offered again, now \(undoManager.undoActionName)")
            XCTAssertFalse(olderIsUndone(), "one Command-Z is one step")
            XCTAssertEqual(state.undoTransactionStackByManager[ObjectIdentifier(undoManager)]?.count, 1)
            await pause()
        }
        XCTAssertEqual(state.allTracks.first?.title, "After")
    }

    func testAnUndoWithTheDriveAwayIsOfferedAgain() async throws { try await check(.canWriteTags) }

    func testAnUndoThatMayNotWriteIsOfferedAgain() async throws { try await check(.neverModifyFiles) }
}

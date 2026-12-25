import XCTest
import SonoKeepTestSupport
@testable import SonoKeepCore
@testable import SonoKeepUI

/// Duplicates moved to the Trash come back only into the library they were taken out of.
@MainActor
final class TrashUndoPerLibraryTests: XCTestCase {
    func testTrashedDuplicatesDoNotComeBackIntoAnotherLibrary() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("SonoKeepTrash-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        let state = AppState(
            appDataDirectory: folder.appendingPathComponent("Data"), inMemory: false, launchOverrides: LaunchOverrides(suppressOnboarding: true)
        )
        await state.ensureBootstrapped()
        let main = try XCTUnwrap(state.activeLibraryEntry)
        let songs = MacRobot.songs(2)
        // Two files that were moved to a made-up Trash.
        let pairs: [(originalURL: URL, trashedURL: URL)] = try songs.indices.map { number in
            let trashed = folder.appendingPathComponent("trashed \(number).wav")
            try TestFixtures.writeTaggedWAV(to: trashed, title: "Song \(number)", durationSeconds: 0.05)
            return (originalURL: folder.appendingPathComponent("song \(number).wav"), trashedURL: trashed)
        }
        let store = DuplicateUndoSessionStore()
        let undo = UndoManager()
        for number in songs.indices {
            store.add(TrashedDuplicateUndoBatch(
                restoredFilePairs: [pairs[number]], removedTracks: [songs[number]], previousKeptTracks: [], previousGroups: [],
                library: state.openLibraryKey
            ), appState: state, undoManager: undo)
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertTrue(store.canUndo(in: state))

        // The button takes back the second one. Command-Z then means the first one.
        _ = await store.undoLastTrashBatch(appState: state)
        XCTAssertEqual(state.allTracks.map(\.id), [songs[1].id])
        XCTAssertTrue(undo.canUndo)

        let other = try state.createNewLibrary(name: "Other")
        let opened = await state.switchLibrary(to: other)
        XCTAssertTrue(opened.succeeded)
        XCTAssertFalse(undo.canUndo)
        XCTAssertFalse(store.canUndo(in: state))
        let nothing = await store.undoLastTrashBatch(appState: state)
        XCTAssertNil(nothing.status)
        XCTAssertTrue(state.allTracks.isEmpty, "A song of the other library came into this one")
        XCTAssertFalse(FileManager.default.fileExists(atPath: pairs[0].originalURL.path))

        let back = await state.switchLibrary(to: main)
        XCTAssertTrue(back.succeeded)
        XCTAssertTrue(store.canUndo(in: state))
        _ = await store.undoLastTrashBatch(appState: state)
        XCTAssertEqual(Set(state.allTracks.map(\.id)), Set(songs.map(\.id)))
        XCTAssertTrue(FileManager.default.fileExists(atPath: pairs[0].originalURL.path))
    }
}

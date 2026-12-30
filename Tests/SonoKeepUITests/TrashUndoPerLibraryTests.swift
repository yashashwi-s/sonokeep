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

    /// The library refuses a song of a music folder it does not have, so the files came back without their songs.
    func testDuplicatesComeBackAfterTheirMusicFolderWasRemoved() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("SonoKeepTrash-\(UUID().uuidString)", isDirectory: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        let state = AppState(appDataDirectory: folder, inMemory: true, launchOverrides: LaunchOverrides(suppressOnboarding: true))
        await state.ensureBootstrapped()
        var song = MacRobot.songs(1)[0]
        song.sourceID = UUID()
        let store = DuplicateUndoSessionStore()
        store.add(TrashedDuplicateUndoBatch(
            restoredFilePairs: [], removedTracks: [song], previousKeptTracks: [], previousGroups: [], library: state.openLibraryKey
        ), appState: state, undoManager: nil)
        let result = await store.undoLastTrashBatch(appState: state)
        XCTAssertNil(result.error)
        XCTAssertEqual(state.allTracks.map(\.id), [song.id])
        XCTAssertNil(state.allTracks.first?.sourceID)
    }

    /// The files lie in the Trash of a drive that is not connected. The undo used to bring back the entries without files
    /// and was gone after that.
    func testUndoWaitsForTheDriveOfTheFiles() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("SonoKeepTrash-\(UUID().uuidString)", isDirectory: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        let state = AppState(appDataDirectory: folder, inMemory: true, launchOverrides: LaunchOverrides(suppressOnboarding: true))
        await state.ensureBootstrapped()
        let drive = URL(fileURLWithPath: "/Volumes/SonoKeep Not Connected", isDirectory: true)
        let store = DuplicateUndoSessionStore()
        let undo = UndoManager()
        store.add(TrashedDuplicateUndoBatch(
            restoredFilePairs: [(drive.appendingPathComponent("song.wav"), drive.appendingPathComponent(".Trashes/501/song.wav"))],
            removedTracks: MacRobot.songs(1), previousKeptTracks: [], previousGroups: [], library: state.openLibraryKey
        ), appState: state, undoManager: undo)
        try await Task.sleep(for: .milliseconds(50))
        for _ in 1...2 {
            undo.undo()
            let isOffered = await eventually { undo.canUndo && state.toast?.isError == true }
            XCTAssertTrue(isOffered)
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertTrue(store.canUndo(in: state))
        XCTAssertTrue(state.allTracks.isEmpty, "The entries come back together with their files")
    }
}

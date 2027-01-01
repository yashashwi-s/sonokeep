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

    /// A server has no Trash and deletes a file for good. Undo brought its song back without a file, and took its plays, its
    /// stars and its heart from the song that was kept.
    func testUndoLeavesOutWhatAServerDeletedForGood() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("SonoKeepTrash-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        let state = AppState(appDataDirectory: folder, inMemory: true, launchOverrides: LaunchOverrides(suppressOnboarding: true))
        await state.ensureBootstrapped()
        let original = folder.appendingPathComponent("local.wav"), trashed = folder.appendingPathComponent("trashed.wav")
        try TestFixtures.writeTaggedWAV(to: trashed, title: "Song", durationSeconds: 0.05)
        let kept = Track(filePath: "/Music/kept.flac", title: "Song", rating: 40, playCount: 10, skipCount: 1)
        let gone = Track(filePath: "/Volumes/Server/copy.mp3", title: "Song", rating: 80, playCount: 5, skipCount: 2, isLoved: true)
        let local = Track(filePath: original.path, title: "Song", rating: 100, playCount: 3, skipCount: 1)
        let other = Track(filePath: "/Music/other.flac", title: "Other")
        try await state.database.upsertTracks([kept, gone, local, other])
        let onlyGone = ManualPlaylist(name: "Server", trackIDs: [other.id, gone.id])
        let both = ManualPlaylist(name: "Both", trackIDs: [gone.id, other.id, local.id])
        for playlist in [onlyGone, both] { try await state.database.upsertManualPlaylist(playlist) }
        await state.reloadTracksFromDatabase()

        // As the page does it after the files went.
        let choice = DuplicateTrashPlan.Choice(keptID: kept.id, duplicates: [gone, local])
        let removedIDs: Set<UUID> = [gone.id, local.id]
        let merged = DuplicateTrashPlan.mergingPlayStats([choice], keptNow: [kept.id: kept], removedIDs: removedIDs)
        try await state.database.upsertTracks(merged.after)
        await state.removeTracksFromLibrary(removedIDs, undoable: false)
        let keptByRemoved = [gone.id: kept.id, local.id: kept.id]
        for var playlist in [onlyGone, both] {
            playlist.trackIDs = DuplicateUndoSessionStore.replacing(keptByRemoved, in: playlist.trackIDs)
            try await state.database.upsertManualPlaylist(playlist)
        }
        let all = TrashedDuplicateUndoBatch(
            restoredFilePairs: [(originalURL: original, trashedURL: trashed)], removedTracks: [gone, local],
            previousKeptTracks: merged.before, mergedKeptTracks: merged.after, previousPlaylists: [onlyGone, both],
            keptByRemoved: keptByRemoved, previousGroups: [], library: state.openLibraryKey
        )
        XCTAssertNil(all.leavingOut([gone.filePath, local.filePath], choices: [choice]), "Nothing can come back")

        let store = DuplicateUndoSessionStore()
        store.add(try XCTUnwrap(all.leavingOut([gone.filePath], choices: [choice])), appState: state, undoManager: nil)
        let result = await store.undoLastTrashBatch(appState: state)
        XCTAssertNil(result.error)
        XCTAssertTrue(FileManager.default.fileExists(atPath: original.path))
        XCTAssertEqual(Set(state.allTracks.map(\.id)), [kept.id, local.id, other.id])
        let song = try XCTUnwrap(state.tracksByID[kept.id])
        XCTAssertEqual(song.playCount, 15)
        XCTAssertEqual(song.skipCount, 3)
        XCTAssertEqual(song.rating, 80)
        XCTAssertTrue(song.isLoved)
        let server = try await state.database.fetchManualPlaylist(id: onlyGone.id)
        XCTAssertEqual(server?.trackIDs, [other.id, kept.id])
        let mixed = try await state.database.fetchManualPlaylist(id: both.id)
        XCTAssertEqual(mixed?.trackIDs, [kept.id, other.id, local.id])
    }
}

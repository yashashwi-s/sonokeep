import XCTest
import SonoKeepTestSupport
@testable import SonoKeepCore
@testable import SonoKeepUI

/// Things chosen in a menu that had no way back.
@MainActor
final class SmallEditsUndoTests: XCTestCase {
    private var folder: URL!
    private var state: AppState!

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("SonoKeepSmall-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        state = AppState(
            appDataDirectory: folder.appendingPathComponent("Data"), inMemory: true, launchOverrides: LaunchOverrides(suppressOnboarding: true)
        )
        await state.ensureBootstrapped()
    }

    override func tearDown() async throws {
        state = nil
        if let folder { try? FileManager.default.removeItem(at: folder) }
    }

    private func add(_ songs: [Track]) async throws {
        try await state.database.upsertTracks(songs)
        await state.reloadTracksFromDatabase()
    }

    func testReloadingTagsCanBeUndone() async throws {
        let file = folder.appendingPathComponent("song.wav")
        try TestFixtures.writeTaggedWAV(to: file, title: "In the File", durationSeconds: 0.05)
        var song = Track(filePath: file.path, format: .wav, durationSeconds: 0.05, title: "Only in the Library", artists: ["A"], album: "B")
        song.userEditedFields = [TrackMetadataField.title.rawValue]
        try await add([song])
        let undo = UndoManager()
        state.undoManager = undo
        let isRead = await state.resyncTracksFromDisk([song.id])
        XCTAssertTrue(isRead)
        XCTAssertEqual(state.allTracks.first?.title, "In the File")
        XCTAssertTrue(undo.canUndo)

        // Rated since then: that stays.
        state.undoManager = nil
        await state.setTrackRating(trackID: song.id, rating: 80)
        state.undoManager = undo
        undo.undo()
        let isBack = await eventually { self.state.allTracks.first?.title == "Only in the Library" }
        XCTAssertTrue(isBack)
        let saved = try await state.database.fetchTracks(ids: [song.id])
        XCTAssertEqual(saved.first?.title, "Only in the Library")
        XCTAssertEqual(saved.first?.album, "B")
        XCTAssertEqual(saved.first?.rating, 80)
        XCTAssertEqual(saved.first?.userEditedFields.contains(TrackMetadataField.title.rawValue), true, "The next scan must not replace it")
        undo.redo()
        let isRedone = await eventually { self.state.allTracks.first?.title == "In the File" }
        XCTAssertTrue(isRedone)
    }

    func testAQueueSavedAsAPlaylistCanBeUndone() async throws {
        let songs = MacRobot.songs(2)
        try await add(songs)
        state.appendToQueue(songs)
        let undo = UndoManager()
        state.undoManager = undo
        await state.saveQueueAsPlaylist(name: "Tonight")
        XCTAssertEqual(state.manualPlaylists.map(\.name), ["Tonight"])
        XCTAssertTrue(undo.canUndo)
        undo.undo()
        let isGone = await eventually { self.state.manualPlaylists.isEmpty }
        XCTAssertTrue(isGone)
    }

    func testAnotherLibraryForgetsSkippedSongs() async throws {
        let songs = MacRobot.songs(1)
        try await add(songs)
        let second = state.makeSecondaryBrowserState()
        let undo = UndoManager()
        second.undoManager = undo
        await second.setTracksSkippedInAutomation(trackIDs: [songs[0].id], isSkipped: true)
        XCTAssertTrue(undo.canUndo)
        state.invalidateAllRegisteredUndoManagers()
        XCTAssertFalse(undo.canUndo)
    }

    func testSongsOfADisconnectedDriveSaySo() async throws {
        var song = MacRobot.songs(1)[0]
        song.isOffline = true
        for action in ["play", "next", "last"] {
            state.toast = nil
            switch action {
            case "play": await state.playTracks([song])
            case "next": state.playNext([song])
            default: state.appendToQueue([song])
            }
            XCTAssertTrue(state.queueManager.queue.isEmpty)
            XCTAssertEqual(state.toast?.title, String(localized: "Track Offline"), action)
        }
        state.toast = nil
        state.appendToQueue([])
        XCTAssertNil(state.toast)
    }

    func testRemovingAMusicFolderSaysWhatHappened() async throws {
        let name = "Drive"
        let source = LibrarySource(name: name, rootPath: "/Volumes/Drive/Music")
        try await state.database.upsertSource(source)
        state.sources = try await state.database.fetchSources()
        await state.removeSource(source, deleteTracks: false)
        XCTAssertFalse(state.sources.contains { $0.id == source.id })
        XCTAssertEqual(state.toast?.title, String(localized: "Music Folder Removed"))
        XCTAssertEqual(state.toast?.detail, String(localized: "Songs from “\(name)” stay in the library. New files in the folder are no longer added."))
    }

    func testRenamingABookmarkCanBeUndone() async throws {
        let song = MacRobot.songs(1)[0]
        try await add([song])
        state.currentTrack = song
        let added = await state.addBookmarkAtCurrentPosition(customName: "First")
        let mark = try XCTUnwrap(added)
        let undo = UndoManager()
        state.undoManager = undo
        await state.renameBookmark(id: mark.id, newName: "First ")
        XCTAssertFalse(undo.canUndo, "Nothing was changed")
        await state.renameBookmark(id: mark.id, newName: "Solo")
        XCTAssertEqual(state.allBookmarks.map(\.name), ["Solo"])
        undo.undo()
        let isBack = await eventually { self.state.allBookmarks.map(\.name) == ["First"] }
        XCTAssertTrue(isBack)
        undo.redo()
        let isRedone = await eventually { self.state.allBookmarks.map(\.name) == ["Solo"] }
        XCTAssertTrue(isRedone)
        let saved = try await state.database.fetchAllBookmarks()
        XCTAssertEqual(saved.map(\.name), ["Solo"])
    }

    func testRenamingAPracticeLoopCanBeUndone() async throws {
        let song = Track(filePath: "/tmp/loop.flac", format: .flac, durationSeconds: 60, title: "Loop")
        try await add([song])
        state.currentTrack = song
        state.setLoopPointA(10)
        state.setLoopPointB(20)
        let made = await state.saveCurrentPracticeLoop(name: "First")
        let loop = try XCTUnwrap(made)
        let undo = UndoManager()
        state.undoManager = undo
        await state.renamePracticeLoop(id: loop.id, name: "Chorus")
        XCTAssertEqual(state.currentTrackPracticeLoops.map(\.name), ["Chorus"])
        undo.undo()
        let isBack = await eventually { self.state.currentTrackPracticeLoops.map(\.name) == ["First"] }
        XCTAssertTrue(isBack)
        undo.redo()
        let isRedone = await eventually { self.state.currentTrackPracticeLoops.map(\.name) == ["Chorus"] }
        XCTAssertTrue(isRedone)
    }
}

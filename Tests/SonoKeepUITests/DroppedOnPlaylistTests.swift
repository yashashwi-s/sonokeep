import AppKit
import Combine
import XCTest
import SonoKeepTestSupport
@testable import SonoKeepCore
@testable import SonoKeepUI

/// Files and folders dropped on a playlist end up in it, not only in the library.
@MainActor
final class DroppedOnPlaylistTests: XCTestCase {
    private var folder: URL!

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("SonoKeepDropped-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        if let folder { try? FileManager.default.removeItem(at: folder) }
    }

    private func makeState() async -> AppState {
        let state = AppState(
            appDataDirectory: folder.appendingPathComponent("Data"), inMemory: true, launchOverrides: LaunchOverrides(suppressOnboarding: true)
        )
        await state.bootstrap()
        state.preferences.hasChosenStartingView = true
        return state
    }

    @discardableResult
    private func writeSong(_ path: String, _ title: String) throws -> URL {
        let url = folder.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try TestFixtures.writeTaggedWAV(to: url, title: title, durationSeconds: 0.05)
        return url
    }

    private func makePlaylist(_ name: String, in state: AppState) async throws -> UUID {
        await state.createManualPlaylist(name: name)
        return try XCTUnwrap(state.manualPlaylists.first { $0.name == name }?.id)
    }

    private func ids(_ playlist: UUID, in state: AppState) -> [UUID] {
        state.manualPlaylists.first { $0.id == playlist }?.trackIDs ?? []
    }

    private func titles(_ playlist: UUID, in state: AppState) async -> [String] {
        await state.resolveFullTracks(ids: ids(playlist, in: state)).map(\.title)
    }

    func testASheetWhoseAudioCannotBeReadIsNotPassedOverWithoutAWord() async throws {
        let state = await makeState()
        try Data("no music".utf8).write(to: folder.appendingPathComponent("side.wav"))
        let sheet = folder.appendingPathComponent("side.cue")
        try "FILE \"side.wav\" WAVE\n  TRACK 01 AUDIO\n    TITLE \"One\"\n    INDEX 01 00:00:00\n"
            .write(to: sheet, atomically: true, encoding: .utf8)
        await state.importDroppedURLs([sheet], isMacAppStore: true)
        XCTAssertTrue(state.allTracks.isEmpty)
        XCTAssertEqual(state.toast?.title, String(localized: "Files Not Added"))
        XCTAssertEqual(state.toast?.isError, true)
    }

    /// A ZIP from a shop, dropped on the empty library of somebody new: nothing happened, and nothing was said.
    func testFilesThatAreNoMusicAreNotPassedOverWithoutAWord() async throws {
        let state = await makeState()
        let archive = folder.appendingPathComponent("album.zip")
        try Data("PK".utf8).write(to: archive)
        await state.importDroppedURLs([archive], isMacAppStore: true)
        XCTAssertEqual(state.toast?.title, String(localized: "Files Not Added"))
        XCTAssertEqual(state.toast?.detail?.contains("album.zip"), true)

        // Beside songs they are left out as before.
        state.toast = nil
        let song = try writeSong("one.wav", "One")
        await state.importDroppedURLs([archive, song], isMacAppStore: true)
        XCTAssertEqual(state.allTracks.map(\.title), ["One"])
        XCTAssertEqual(state.toast?.title, String(localized: "Imported Tracks"))
    }

    func testADroppedFolderLandsInThePlaylistInItsOrderAndCanBeUndone() async throws {
        let state = await makeState()
        let name = "Evening"
        let playlist = try await makePlaylist(name, in: state)
        let known = try writeSong("Album/CD1/02 b.wav", "Two")
        try writeSong("Album/CD1/10 c.wav", "Ten")
        try writeSong("Album/CD1/01 a.wav", "One")
        try writeSong("Album/CD2/01 d.wav", "Next disc")
        let already = try writeSong("Other/z.wav", "Already here")
        await state.importDroppedURLs([known, already], isMacAppStore: false)
        await state.addTracks(try await state.database.fetchTracks(filePath: already.standardizedFileURL.path).map(\.id), toManualPlaylist: playlist)
        let before = ids(playlist, in: state)
        XCTAssertEqual(before.count, 1)

        let undo = UndoManager()
        state.undoManager = undo
        await state.importDroppedURLs([folder.appendingPathComponent("Album")], targetPlaylistID: playlist, isMacAppStore: false)
        let after = ids(playlist, in: state)
        let shown = await titles(playlist, in: state)
        XCTAssertEqual(shown, ["Already here", "One", "Two", "Ten", "Next disc"])
        XCTAssertEqual(state.allTracks.count, 5, "A song the library had must not be there twice")
        XCTAssertEqual(state.toast?.title, String(localized: "Added to \(name)"))
        XCTAssertEqual(state.toast?.detail, countText(4, "track"))

        undo.undo()
        let isBack = await eventually { self.ids(playlist, in: state) == before }
        XCTAssertTrue(isBack)
        undo.redo()
        let isThere = await eventually { self.ids(playlist, in: state) == after }
        XCTAssertTrue(isThere)
    }

    func testSongsAndFoldersKeepTheOrderOfTheDrop() async throws {
        let state = await makeState()
        let folders = state.sources.count
        let playlist = try await makePlaylist("Mixed", in: state)
        let new = try writeSong("Loose/new.wav", "New")
        let known = try writeSong("Loose/known.wav", "Known")
        let last = try writeSong("Loose/a last.wav", "Last")
        let inside = try writeSong("Box/1.wav", "Inside")
        await state.importDroppedURLs([known], isMacAppStore: false)

        let box = folder.appendingPathComponent("Box", isDirectory: true)
        // The open folder's own file comes along, as from a Finder list.
        await state.importDroppedURLs([new, known, box, inside, last], targetPlaylistID: playlist, isMacAppStore: false)
        let shown = await titles(playlist, in: state)
        XCTAssertEqual(shown, ["New", "Known", "Inside", "Last"])
        XCTAssertEqual(state.sources.count, folders + 1)
    }

    func testAPartOfALibraryFolderIsNoNewLibraryFolder() async throws {
        let state = await makeState()
        let playlist = try await makePlaylist("Part", in: state)
        try writeSong("Music/A/1.wav", "First")
        try writeSong("Music/B/1.wav", "Other")
        await state.importDroppedURLs([folder.appendingPathComponent("Music")], isMacAppStore: false)
        let folders = state.sources.count

        await state.importDroppedURLs([folder.appendingPathComponent("Music/A")], targetPlaylistID: playlist, isMacAppStore: false)
        var shown = await titles(playlist, in: state)
        XCTAssertEqual(shown, ["First"])
        try writeSong("Music/A/2.wav", "Second")
        await state.importDroppedURLs([folder.appendingPathComponent("Music/A")], targetPlaylistID: playlist, isMacAppStore: false)
        shown = await titles(playlist, in: state)
        XCTAssertEqual(shown, ["First", "First", "Second"])
        XCTAssertEqual(state.sources.count, folders)
    }

    func testAStoppedScanStillPutsWhatItReadInThePlaylist() async throws {
        let state = await makeState()
        let playlist = try await makePlaylist("Long", in: state)
        for number in 1...200 { try writeSong(String(format: "Big/%03d.wav", number), "Song \(number)") }

        let stopping = state.$allTracks.sink { tracks in
            if state.isScanning, !tracks.isEmpty { state.runningWork.stopAll() }
        }
        await state.importDroppedURLs([folder.appendingPathComponent("Big")], targetPlaylistID: playlist, isMacAppStore: false)
        stopping.cancel()

        let shown = await titles(playlist, in: state)
        XCTAssertFalse(shown.isEmpty)
        XCTAssertLessThan(shown.count, 200)
        XCTAssertEqual(shown, (1...max(1, shown.count)).map { "Song \($0)" })
        XCTAssertEqual(state.toast?.title, String(localized: "Adding Stopped"))
        XCTAssertTrue(state.toast?.detail?.contains(countText(shown.count, "track")) == true, state.toast?.detail ?? "no message")
    }

    func testSongsFromAnotherWindowAreReadByTheirIDs() throws {
        let songs = MacRobot.songs(3)
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        pasteboard.clearContents()
        pasteboard.writeObjects(songs.map { song in
            let item = NSPasteboardItem()
            item.setString("file:///Records/whole%20album.flac", forType: .fileURL)
            item.setString(song.id.uuidString, forType: .sonoKeepTrackID)
            return item
        })
        XCTAssertEqual(AppKitTrackTableRepresentable.Coordinator.draggedSongs(on: pasteboard), songs.map(\.id))
    }
}

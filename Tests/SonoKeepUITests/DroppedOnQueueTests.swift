import UniformTypeIdentifiers
import XCTest
import SonoKeepTestSupport
@testable import SonoKeepCore
@testable import SonoKeepUI

/// Files and folders from the Finder dropped on the queue.
@MainActor
final class DroppedOnQueueTests: XCTestCase {
    private var folder: URL!

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("SonoKeepQueueDrop-\(UUID().uuidString)", isDirectory: true)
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

    private func titles(_ state: AppState) async -> [String] {
        await state.resolveFullTracks(ids: state.queueManager.queue).map(\.title)
    }

    func testAFolderAndASongGoToTheEndOfTheQueueInOneStep() async throws {
        let state = await makeState()
        let known = try writeSong("Loose/known.wav", "Known")
        await state.importDroppedURLs([known], isMacAppStore: false)
        state.appendToQueue(state.allTracks)
        let before = state.queueManager.queue
        XCTAssertEqual(before.count, 1)

        try writeSong("Album/2.wav", "Two")
        try writeSong("Album/1.wav", "One")
        let new = try writeSong("Loose/new.wav", "New")
        let undo = UndoManager()
        state.undoManager = undo
        await state.importDroppedURLsToQueue([folder.appendingPathComponent("Album", isDirectory: true), new, known], isMacAppStore: false)
        let shown = await titles(state)
        XCTAssertEqual(shown, ["Known", "One", "Two", "New", "Known"])
        XCTAssertEqual(state.allTracks.count, 4, "A song the library had must not be there twice")
        XCTAssertEqual(state.toast?.title, String(localized: "Added to Queue"))

        let after = state.queueManager.queue
        undo.undo()
        let isBack = await eventually { state.queueManager.queue == before }
        XCTAssertTrue(isBack)
        XCTAssertEqual(state.allTracks.count, 4, "The songs stay in the library")
        undo.redo()
        let isThere = await eventually { state.queueManager.queue == after }
        XCTAssertTrue(isThere)
    }

    func testAFileFromTheFinderDroppedInTheSecondWindow() async throws {
        let state = await makeState()
        let second = state.makeSecondaryBrowserState()
        let song = try writeSong("one.wav", "One")
        XCTAssertTrue(DroppedSongs.songAndFileTypes.contains(.fileURL))
        XCTAssertTrue(second.queueDropped([NSItemProvider(object: song as NSURL)]))
        let isThere = await eventually { state.queueManager.queue.count == 1 }
        XCTAssertTrue(isThere)
        let shown = await titles(state)
        XCTAssertEqual(shown, ["One"])
    }

    func testAFileThatCannotBeReadIsNamed() async throws {
        let state = await makeState()
        let song = try writeSong("one.wav", "One")
        let broken = folder.appendingPathComponent("broken.flac")
        try Data("no music".utf8).write(to: broken)
        await state.importDroppedURLsToQueue([song, broken], isMacAppStore: false)
        XCTAssertEqual(state.queueManager.queue.count, 1)
        let unread = countText(1, "file")
        XCTAssertEqual(state.toast?.title, String(localized: "Added to Queue"))
        XCTAssertTrue(state.toast?.detail?.contains(String(localized: "Could not be read: \(unread).")) == true, state.toast?.detail ?? "")
    }
}

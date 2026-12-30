import XCTest
import SonoKeepTestSupport
@testable import SonoKeepCore
@testable import SonoKeepMetadata
@testable import SonoKeepUI

/// Albums filed from the Inbox go back only while the library they were filed into is open.
@MainActor
final class InboxUndoPerLibraryTests: XCTestCase {
    private var folder: URL!
    private var state: AppState!
    private let pattern = "%album%/%title%"

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("SonoKeepFiling-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        state = AppState(
            appDataDirectory: folder.appendingPathComponent("Data"), inMemory: false, launchOverrides: LaunchOverrides(suppressOnboarding: true)
        )
        await state.ensureBootstrapped()
        state.preferences.tagWritePolicy = .canWriteTags
    }

    override func tearDown() async throws {
        state = nil
        if let folder { try? FileManager.default.removeItem(at: folder) }
    }

    private func album(_ name: String) throws -> InboxAlbumGroup {
        let source = folder.appendingPathComponent("Inbox/\(name)", isDirectory: true)
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        let file = source.appendingPathComponent("song.wav")
        try TestFixtures.writeTaggedWAV(to: file, title: "Song", durationSeconds: 0.05)
        let track = Track(filePath: file.path, format: .wav, durationSeconds: 0.05, title: "Song", artists: ["A"], album: name)
        return InboxAlbumGroup(
            artist: "A", album: name, sourceDirectory: source,
            tracks: [InboxTrackItem(track: track, sourceURL: file, proposedDestinationURL: file)]
        )
    }

    private func isInInbox(_ album: InboxAlbumGroup) -> Bool {
        FileManager.default.fileExists(atPath: album.tracks[0].sourceURL.path)
    }

    func testFilingIsUndoneOnlyInItsOwnLibrary() async throws {
        let main = try XCTUnwrap(state.activeLibraryEntry)
        let store = InboxSessionStore(inboxService: NewMusicInboxService())
        let first = try album("First"), second = try album("Second")
        let undo = UndoManager()
        try await store.file([first], to: folder.appendingPathComponent("Music A"), pattern: pattern, appState: state, undoManager: undo)
        XCTAssertFalse(isInInbox(first))
        XCTAssertTrue(undo.canUndo)
        XCTAssertTrue(store.canUndoFiling(in: state))
        store.setCustomDestination(folder.appendingPathComponent("Music A"), for: state)

        let other = try state.createNewLibrary(name: "Other")
        state.activeRadioSeedTrack = Track(filePath: "/Music/seed.flac", title: "Seed")
        let window = state.makeSecondaryBrowserState()
        window.activeRadioSeedTrack = state.activeRadioSeedTrack
        let opened = await state.switchLibrary(to: other)
        XCTAssertNil(state.activeRadioSeedTrack, "A song of the library that was closed")
        XCTAssertNil(window.activeRadioSeedTrack, "The same in a second window")
        XCTAssertTrue(opened.succeeded)
        XCTAssertFalse(undo.canUndo, "Edit > Undo still offers the filing of the other library")
        XCTAssertFalse(store.canUndoFiling(in: state))
        XCTAssertNil(store.customDestination(for: state), "The folder was chosen for the other library")
        let nothing = await store.undoLastFiling(appState: state)
        XCTAssertEqual(nothing.undoneCount, 0)
        XCTAssertNil(nothing.error)
        XCTAssertFalse(isInInbox(first))

        // A filing here is the newest one, but not the one of the first library.
        state.preferences.tagWritePolicy = .canWriteTags
        try await store.file([second], to: folder.appendingPathComponent("Music B"), pattern: pattern, appState: state, undoManager: nil)
        XCTAssertTrue(store.canUndoFiling(in: state))
        let back = await state.switchLibrary(to: main)
        XCTAssertTrue(back.succeeded)
        state.preferences.tagWritePolicy = .canWriteTags
        let undone = await store.undoLastFiling(appState: state)
        XCTAssertEqual(undone.undoneCount, 1)
        XCTAssertTrue(isInInbox(first))
        XCTAssertFalse(isInInbox(second))
        XCTAssertTrue(state.allTracks.isEmpty)
        XCTAssertFalse(store.canUndoFiling(in: state))
    }

    /// The playing song was taken out of the queue. After a visit to another library the song before it came again.
    func testTheQueueGoesOnAfterAnotherLibraryWithTheSongThatWasNext() async throws {
        let main = try XCTUnwrap(state.activeLibraryEntry)
        let songs = (1...3).map { Track(filePath: "/Music/\($0).flac", format: .flac, title: "Song \($0)") }
        try await state.database.upsertTracks(songs)
        await state.reloadTracksFromDatabase()
        for isTakenOut in [false, true] {
            state.queueManager.replaceQueue(songs.map(\.id), startAt: 1)
            if isTakenOut { state.queueManager.remove(at: 1) }
            state.syncQueueSnapshot()
            let other = try state.createNewLibrary(name: "Other \(isTakenOut)")
            let opened = await state.switchLibrary(to: other)
            XCTAssertTrue(opened.succeeded)
            XCTAssertTrue(state.queueManager.queue.isEmpty)
            let back = await state.switchLibrary(to: main)
            XCTAssertTrue(back.succeeded)
            XCTAssertEqual(state.queueManager.currentTrackID, songs[isTakenOut ? 2 : 1].id, "taken out: \(isTakenOut)")
        }
    }

    func testCommandZAfterTheUndoButtonDoesNotTakeBackAnOlderFiling() async throws {
        let store = InboxSessionStore(inboxService: NewMusicInboxService())
        let first = try album("First"), second = try album("Second")
        let undo = UndoManager()
        for album in [first, second] {
            try await store.file([album], to: folder.appendingPathComponent("Music"), pattern: pattern, appState: state, undoManager: undo)
            // Each in an event of its own, as by hand.
            try await Task.sleep(for: .milliseconds(50))
        }
        _ = await store.undoLastFiling(appState: state)
        XCTAssertTrue(isInInbox(second))
        XCTAssertFalse(isInInbox(first))
        XCTAssertTrue(undo.canUndo)
        undo.undo()
        let isBack = await eventually { self.isInInbox(first) }
        XCTAssertTrue(isBack, "The next step in Edit > Undo is the first album")
    }
}

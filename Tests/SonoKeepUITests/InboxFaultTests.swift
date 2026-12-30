import XCTest
import SonoKeepTestSupport
@testable import SonoKeepCore
@testable import SonoKeepMetadata
@testable import SonoKeepUI

/// The Inbox when things happen at the same time.
@MainActor
final class InboxFaultTests: XCTestCase {
    private var folder: URL!
    private var state: AppState!
    private let pattern = "%album%/%title%"

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("SonoKeepInbox-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        state = AppState(
            appDataDirectory: folder.appendingPathComponent("Data"), inMemory: true, launchOverrides: LaunchOverrides(suppressOnboarding: true)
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

    /// Command-Return pressed twice reached for the same files twice: the second one said that filing had failed.
    func testFilingTwiceAtOnceFilesOnce() async throws {
        let store = InboxSessionStore(inboxService: NewMusicInboxService())
        let once = try album("Twice"), music = folder.appendingPathComponent("Music")
        let state = try XCTUnwrap(self.state), pattern = pattern
        let first = Task { try await store.file([once], to: music, pattern: pattern, appState: state, undoManager: nil) }
        let second = Task { try await store.file([once], to: music, pattern: pattern, appState: state, undoManager: nil) }
        let filed = [try await first.value, try await second.value]
        XCTAssertEqual(filed.filter { $0 }.count, 1)
        XCTAssertFalse(isInInbox(once))
        XCTAssertFalse(store.isMovingFiles)
        XCTAssertEqual(state.allTracks.count, 1)
    }

    /// A double click on Undo also took back the filing before the last one.
    func testUndoClickedTwiceTakesBackOneFiling() async throws {
        let state = try XCTUnwrap(self.state)
        let store = InboxSessionStore(inboxService: NewMusicInboxService())
        let old = try album("Old"), new = try album("New"), music = folder.appendingPathComponent("Music")
        try await store.file([old], to: music, pattern: pattern, appState: state, undoManager: nil)
        try await store.file([new], to: music, pattern: pattern, appState: state, undoManager: nil)
        let first = Task { await store.undoLastFiling(appState: state).undoneCount }
        let second = Task { await store.undoLastFiling(appState: state).undoneCount }
        let undone = await first.value + second.value
        XCTAssertEqual(undone, 1)
        XCTAssertTrue(isInInbox(new))
        XCTAssertFalse(isInInbox(old))
    }

    /// Every scan gave the same albums new names of its own: what was selected, opened or corrected was lost with each letter
    /// typed into the organization rule.
    func testAlbumsStayTheSameAfterAnotherScan() throws {
        var known = try album("Known")
        known.artist = "Corrected"
        let again = try album("Known"), arrived = try album("Arrived")
        let merged = InboxSessionStore.recognized([arrived, again], from: [known])
        XCTAssertEqual(merged.map(\.album), ["Arrived", "Known"])
        XCTAssertEqual(merged[1].id, known.id)
        XCTAssertNotEqual(merged[0].id, known.id)
        // Two albums in one folder with the same name keep different ids.
        let twins = InboxSessionStore.recognized([again, again], from: [known])
        XCTAssertEqual(Set(twins.map(\.id)).count, 2)
    }

    /// Loose songs of two albums in the download folder: dismissing one album hid the other one, and every later one too.
    func testAnAlbumIsNotKnownByItsFolderAlone() throws {
        let one = try album("One")
        var other = one
        other.album = "Other"
        XCTAssertNotEqual(InboxSessionStore.key(one), InboxSessionStore.key(other))
        XCTAssertEqual(InboxSessionStore.key(one), InboxSessionStore.key(one))
        // The same name by another artist is another album too.
        var namesake = one
        namesake.artist = "B"
        XCTAssertNotEqual(InboxSessionStore.dismissalKey(one), InboxSessionStore.dismissalKey(namesake))
        XCTAssertEqual(InboxSessionStore.dismissalKey(one), InboxSessionStore.dismissalKey(one))
    }

    /// An archive stayed in the list after it was unpacked, beside its own album.
    func testAnUnpackedArchiveLeavesTheList() {
        let store = InboxSessionStore(inboxService: NewMusicInboxService())
        let done = PendingInboxZipArchive(archiveURL: folder.appendingPathComponent("a.zip"), fileSizeBytes: 10)
        let open = PendingInboxZipArchive(archiveURL: folder.appendingPathComponent("b.zip"), fileSizeBytes: 10)
        store.noteUnpacked(done)
        XCTAssertEqual(store.notUnpacked([done, open]), [open])
        let downloadedAgain = PendingInboxZipArchive(archiveURL: done.archiveURL, fileSizeBytes: 11)
        XCTAssertEqual(store.notUnpacked([downloadedAgain]), [downloadedAgain])
    }

    /// Downloads that arrived while the page was open showed only after a click on Rescan, although it says "Watching".
    func testAnArrivedDownloadIsNoticed() throws {
        _ = try album("First")
        let inbox = folder.appendingPathComponent("Inbox")
        let before = InboxSessionStore.contents(of: [inbox])
        XCTAssertEqual(before.count, 1)
        XCTAssertEqual(InboxSessionStore.contents(of: [inbox]), before, "Nothing new, no scan")
        _ = try album("Second")
        XCTAssertNotEqual(InboxSessionStore.contents(of: [inbox]), before)
    }

    /// The same album downloaded twice and both filed together: both wanted the same place, so nothing was filed at all.
    func testTwoAlbumsOfTheSameNameAreFiledTogether() async throws {
        let store = InboxSessionStore(inboxService: NewMusicInboxService())
        var first = try album("Download"), second = try album("Download (1)")
        first.tracks[0].track.album = "Same"
        second.tracks[0].track.album = "Same"
        try await store.file([first, second], to: folder.appendingPathComponent("Music"), pattern: pattern, appState: state, undoManager: nil)
        XCTAssertFalse(isInInbox(first))
        XCTAssertFalse(isInInbox(second))
        let places = Set(state.allTracks.map(\.filePath))
        XCTAssertEqual(places.count, 2)
        XCTAssertTrue(places.allSatisfy { FileManager.default.fileExists(atPath: $0) })
        let undone = await store.undoLastFiling(appState: state)
        XCTAssertEqual(undone.undoneCount, 2)
        XCTAssertTrue(isInInbox(first))
        XCTAssertTrue(isInInbox(second))
    }

    /// The library file could not be written: the albums were moved, called filed, and were in no list.
    func testAlbumsThatCannotBeSavedGoBackToTheInbox() async throws {
        let state = try XCTUnwrap(self.state)
        let store = InboxSessionStore(inboxService: NewMusicInboxService())
        let album = try album("Unsaved"), undo = UndoManager()
        state.onBeforeSavingTagsForTesting = { [weak state] in state?.database.closeSynchronously() }
        do {
            try await store.file([album], to: folder.appendingPathComponent("Music"), pattern: pattern, appState: state, undoManager: undo)
            XCTFail("it was not saved")
        } catch {}
        XCTAssertTrue(isInInbox(album))
        XCTAssertFalse(store.canUndoFiling(in: state), "everything is back already")
        XCTAssertFalse(undo.canUndo)
        XCTAssertEqual(state.activeWriteOperationCount, 0)
    }

    /// The same, and the way back is blocked too: then the files are still in the music folder, and Undo has to know them.
    func testUndoKnowsTheFilesThatCouldNotGoBack() async throws {
        let state = try XCTUnwrap(self.state)
        let store = InboxSessionStore(inboxService: NewMusicInboxService())
        let album = try album("Blocked"), undo = UndoManager(), source = album.sourceDirectory
        state.onBeforeSavingTagsForTesting = { [weak state] in
            state?.database.closeSynchronously()
            // A file where the folder of the album was.
            try? FileManager.default.removeItem(at: source)
            XCTAssertTrue(FileManager.default.createFile(atPath: source.path, contents: Data()))
        }
        do {
            try await store.file([album], to: folder.appendingPathComponent("Music"), pattern: pattern, appState: state, undoManager: undo)
            XCTFail("it was not saved")
        } catch {}
        XCTAssertFalse(isInInbox(album))
        XCTAssertTrue(store.canUndoFiling(in: state))
        XCTAssertTrue(undo.canUndo)
        try FileManager.default.removeItem(at: source)
        let undone = await store.undoLastFiling(appState: state)
        XCTAssertEqual(undone.undoneCount, 1)
        XCTAssertTrue(isInInbox(album))
    }

    /// Filing a large album takes longer than the music folder needs to report its first file: that song was there twice.
    func testASongReportedWhileItIsFiledIsThereOnce() async throws {
        let state = try XCTUnwrap(self.state)
        let store = InboxSessionStore(inboxService: NewMusicInboxService())
        let album = try album("Large"), music = folder.appendingPathComponent("Music")
        let source = LibrarySource(name: "Music", rootPath: music.path, watchEnabled: false)
        try await state.database.upsertSource(source)
        state.sources = [source]
        var watcher: Task<Void, Never>?
        state.onBeforeSavingTagsForTesting = { [weak state] in
            watcher = Task { @MainActor [weak state] in
                await state?.handleFileWatchEvent(.added(url: music.appendingPathComponent("Large/Song.wav"), sourceID: source.id))
            }
            try? await Task.sleep(for: .milliseconds(300))
        }
        try await store.file([album], to: music, pattern: pattern, appState: state, undoManager: nil)
        await watcher?.value
        let songs = try await state.database.fetchAllTracks()
        XCTAssertEqual(songs.map(\.id), [album.tracks[0].track.id])
        XCTAssertTrue(songs.allSatisfy { FileManager.default.fileExists(atPath: $0.filePath) })
    }
}

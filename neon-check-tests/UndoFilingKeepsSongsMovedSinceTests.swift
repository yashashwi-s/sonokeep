import XCTest
import SonoKeepTestSupport
@testable import SonoKeepCore
@testable import SonoKeepMetadata
@testable import SonoKeepUI

/// Target: SonoKeepUITests. An album was filed, then its folder in the library got another name, and the library followed.
/// Undo Filing finds the file at neither of its two places. The song did not go back to the Inbox, so it has to stay in the
/// library, with its rating.
@MainActor
final class UndoFilingKeepsSongsMovedSinceTests: XCTestCase {
    private var folder: URL!
    private var state: AppState!

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("SonoKeepMoved-\(UUID().uuidString)", isDirectory: true)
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

    func testASongWhoseFolderWasRenamedAfterFilingStaysInTheLibrary() async throws {
        let state = try XCTUnwrap(self.state)
        let inbox = folder.appendingPathComponent("Inbox/Album", isDirectory: true)
        try FileManager.default.createDirectory(at: inbox, withIntermediateDirectories: true)
        let file = inbox.appendingPathComponent("song.wav")
        try TestFixtures.writeTaggedWAV(to: file, title: "Song", durationSeconds: 0.05)
        let track = Track(filePath: file.path, format: .wav, durationSeconds: 0.05, title: "Song", artists: ["A"], album: "Album")
        let group = InboxAlbumGroup(
            artist: "A", album: "Album", sourceDirectory: inbox,
            tracks: [InboxTrackItem(track: track, sourceURL: file, proposedDestinationURL: file)]
        )
        let store = InboxSessionStore(inboxService: NewMusicInboxService())
        let music = folder.appendingPathComponent("Music", isDirectory: true)
        try await store.file([group], to: music, pattern: "%album%/%title%", appState: state, undoManager: nil)
        let filed = try XCTUnwrap(state.allTracks.first)

        let filedFile = URL(fileURLWithPath: filed.filePath)
        let renamed = music.appendingPathComponent("Album, Remastered", isDirectory: true)
        try FileManager.default.moveItem(at: filedFile.deletingLastPathComponent(), to: renamed)
        let nowAt = renamed.appendingPathComponent(filedFile.lastPathComponent)
        var moved = filed
        moved.filePath = nowAt.path
        try await state.database.upsertTracks([moved])
        try await state.database.setRating(trackID: filed.id, rating: 5)
        await state.reloadTracksFromDatabase()

        _ = await store.undoLastFiling(appState: state)

        XCTAssertTrue(FileManager.default.fileExists(atPath: nowAt.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path), "Nothing went back to the Inbox")
        let stored = try await state.database.fetchTrack(id: filed.id)
        XCTAssertEqual(stored?.filePath, nowAt.path, "The song was taken out of the library although its file is still there")
        XCTAssertEqual(stored?.rating, 5)
    }
}

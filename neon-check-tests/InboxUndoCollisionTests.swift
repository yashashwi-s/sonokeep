import XCTest
import SonoKeepTestSupport
@testable import SonoKeepCore
@testable import SonoKeepMetadata
@testable import SonoKeepUI

/// Target: SonoKeepUITests. For numbers 37 and 38.
/// Undo Filing when one of the songs cannot go back, because the same file lies in the Inbox again.
@MainActor
final class InboxUndoCollisionTests: XCTestCase {
    private var folder: URL!
    private var state: AppState!
    private let pattern = "%album%/%title%"

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("SonoKeepCollision-\(UUID().uuidString)", isDirectory: true)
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

    /// The same album is downloaded once more after it was filed.
    private func arriveAgain(_ album: InboxAlbumGroup) throws -> Data {
        let file = album.tracks[0].sourceURL
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        let bytes = Data("the second download".utf8)
        try bytes.write(to: file)
        return bytes
    }

    private func isInInbox(_ album: InboxAlbumGroup) -> Bool {
        FileManager.default.fileExists(atPath: album.tracks[0].sourceURL.path)
    }

    func testAnAlbumThatWentBackLeavesTheLibraryEvenWhenAnotherOneCouldNot() async throws {
        let store = InboxSessionStore(inboxService: NewMusicInboxService())
        let goesBack = try album("Goes Back"), blocked = try album("Blocked")
        try await store.file(
            [goesBack, blocked], to: folder.appendingPathComponent("Music"), pattern: pattern, appState: state, undoManager: nil
        )
        XCTAssertEqual(state.allTracks.count, 2)
        _ = try arriveAgain(blocked)

        _ = await store.undoLastFiling(appState: state)
        XCTAssertTrue(isInInbox(goesBack))
        XCTAssertFalse(
            state.allTracks.contains { $0.album == "Goes Back" }, "The file is back in the Inbox, but the library still lists the song"
        )
    }

    func testASongThatLiesInTheInboxAgainDoesNotBlockOlderFilings() async throws {
        let store = InboxSessionStore(inboxService: NewMusicInboxService())
        let older = try album("Older"), newer = try album("Newer"), music = folder.appendingPathComponent("Music")
        try await store.file([older], to: music, pattern: pattern, appState: state, undoManager: nil)
        try await store.file([newer], to: music, pattern: pattern, appState: state, undoManager: nil)
        let secondDownload = try arriveAgain(newer)

        for _ in 1...3 { _ = await store.undoLastFiling(appState: state) }
        XCTAssertTrue(isInInbox(older), "Every try stops at the newer filing")
        XCTAssertEqual(try Data(contentsOf: newer.tracks[0].sourceURL), secondDownload, "The file in the Inbox must not be overwritten")
    }
}

import XCTest
@testable import SonoKeepAudio
import SonoKeepCore
@testable import SonoKeep

/// The tool pages, the Mac Remote and the keyboard of the iPad, ninth round.
@MainActor
final class MobileRound9IpadTests: XCTestCase {
    private var folder: URL!

    override func setUp() async throws {
        try await super.setUp()
        folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("SonoKeepRound9Ipad-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: folder)
        try await super.tearDown()
    }

    private func makeDefaults() throws -> UserDefaults {
        try XCTUnwrap(UserDefaults(suiteName: "audio.sonokeep.tests.round9ipad.\(UUID().uuidString)"))
    }

    /// Ten seconds of silence.
    private func writeSong(_ title: String) throws -> Track {
        let size = 10 * 16_000
        var file = Data()
        func text(_ value: String) { file.append(contentsOf: Array(value.utf8)) }
        func number<T: FixedWidthInteger>(_ value: T) {
            withUnsafeBytes(of: value.littleEndian) { file.append(contentsOf: $0) }
        }
        text("RIFF"); number(UInt32(36 + size)); text("WAVE")
        text("fmt "); number(UInt32(16)); number(UInt16(1)); number(UInt16(1))
        number(UInt32(8_000)); number(UInt32(16_000)); number(UInt16(2)); number(UInt16(16))
        text("data"); number(UInt32(size))
        file.append(Data(count: size))
        let url = folder.appendingPathComponent("\(title).wav")
        try file.write(to: url)
        return Track(filePath: url.path, format: .wav, sampleRate: 8_000, bitDepth: 16, channels: 1,
                     durationSeconds: 10, title: title, artists: ["Artist"], album: "Album")
    }

    private func makeWorkspace(songs: [Track]) async throws -> MobileMusicWorkspace {
        let database = try LibraryDatabase(inMemory: true)
        try await database.upsertTracks(songs)
        let store = MobileLibraryStore(database: database, inMemory: true, musicDirectoryURL: folder,
                                       userDefaults: try makeDefaults())
        await store.reload()
        let player = MobilePlaybackController(
            database: database, engine: MobileAudioEngine(enableAudioSession: false),
            musicDirectoryURL: folder, userDefaults: try makeDefaults(), enableSystemIntegration: false
        )
        let importer = MobileImportManager(
            database: database,
            musicDirectoryURL: folder,
            artworkCacheDirectoryURL: folder.appendingPathComponent("Artwork", isDirectory: true),
            shareInboxDirectoryURL: folder.appendingPathComponent("Inbox", isDirectory: true),
            linkedFoldersStore: LinkedFoldersStore(storageURL: folder.appendingPathComponent("links.json")),
            preferredWiFiPort: 0
        )
        return MobileMusicWorkspace(store: store, player: player, importer: importer)
    }

    /// The bench shows its Play button also while the music is paused. It put the one song in the place of the queue.
    func testPlayOnTheBenchGoesOnWithAPausedQueue() async throws {
        let songs = [try writeSong("First"), try writeSong("Second")]
        let workspace = try await makeWorkspace(songs: songs)
        let player = workspace.player
        defer { player.stopPlayback() }
        await player.play(tracks: songs, startingAt: 1)
        player.pausePlayback()
        XCTAssertFalse(player.isPlaying)

        workspace.open(.bench)
        XCTAssertEqual(workspace.selection?.trackID, songs[1].id)
        await workspace.playSelection()
        XCTAssertEqual(player.queue.map(\.id), songs.map(\.id))
        XCTAssertEqual(player.currentQueueIndex, 1)
        XCTAssertTrue(player.isPlaying)
    }

    /// A song whose file is gone left the page as it was, without a word.
    func testPlayOnTheBenchSaysWhyNothingIsHeard() async throws {
        let song = try writeSong("Gone")
        let workspace = try await makeWorkspace(songs: [song])
        defer { workspace.player.stopPlayback() }
        try FileManager.default.removeItem(atPath: song.filePath)
        workspace.select(song.id)
        await workspace.playSelection()
        XCTAssertNotNil(workspace.error)
    }

    func testTheWorkspaceKnowsThePageOnTop() async throws {
        let workspace = try await makeWorkspace(songs: [try writeSong("Only")])
        XCTAssertNil(workspace.shownSurface)
        workspace.open(.map)
        XCTAssertEqual(workspace.shownSurface, .map)
        workspace.open(.lines)
        XCTAssertEqual(workspace.shownSurface, .lines)
        workspace.returnToOrigin()
        XCTAssertEqual(workspace.shownSurface, .map)
    }

    /// A single missed answer emptied the page of the Mac Remote for a moment.
    func testTheMacStaysOnThePageWhileItIsAskedAgain() {
        XCTAssertTrue(MobileRemoteControlClient.keepsMacOnPage(in: .connected))
        XCTAssertTrue(MobileRemoteControlClient.keepsMacOnPage(in: .reconnecting))
        XCTAssertFalse(MobileRemoteControlClient.keepsMacOnPage(in: .connecting))
        XCTAssertFalse(MobileRemoteControlClient.keepsMacOnPage(in: .disconnected))
        XCTAssertFalse(MobileRemoteControlClient.keepsMacOnPage(in: .failed("Gone")))
    }

    /// "2 ALBUMS" stood on the Travel Vault although one of them had been deleted, and nothing on the page could unpin it.
    func testPinsOfDeletedAlbumsAreNotCounted() {
        let here = Track(filePath: "/music/a.flac", title: "One", artists: ["Artist"], album: "Here")
        let gone = Track(filePath: "/music/b.flac", title: "Two", artists: ["Artist"], album: "Gone")
        let pinned: Set<String> = [
            TravelVaultPlanner.canonicalAlbumKey(for: here), TravelVaultPlanner.canonicalAlbumKey(for: gone)
        ]
        let left = pinned.intersection(MobileTravelVaultView.albumKeys(of: [here]))
        XCTAssertEqual(left, [TravelVaultPlanner.canonicalAlbumKey(for: here)])
    }

    /// Turning the iPad gave the player one column instead of two, and lyrics being set in time went with the old panel.
    func testAnOpenSheetKeepsTheColumnsOfThePlayer() throws {
        let workspace = IPadWorkspacePresentation(preferences: MobileInspectorPreferences(defaults: try makeDefaults()))
        XCTAssertFalse(workspace.layout(shown: nil, measured: false))
        XCTAssertFalse(workspace.layout(shown: true, measured: false), "No sheet is open")

        let sheet = UUID()
        workspace.sheetOpened(sheet)
        XCTAssertTrue(workspace.layout(shown: true, measured: false))
        XCTAssertFalse(workspace.layout(shown: false, measured: true))
        XCTAssertTrue(workspace.layout(shown: nil, measured: true), "Nothing is on screen yet")

        workspace.sheetClosed(sheet)
        XCTAssertFalse(workspace.layout(shown: true, measured: false))
        XCTAssertTrue(workspace.layout(shown: false, measured: true))
    }
}

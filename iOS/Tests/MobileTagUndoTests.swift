import SonoKeepCore
import XCTest
@testable import SonoKeep

/// Undo of tag edits, songs that are gone, songs that are in a playlist already, and saved queues deleted during a reload.
@MainActor
final class MobileTagUndoTests: XCTestCase {
    private var cacheDirectory: URL!
    private var database: LibraryDatabase!
    private var store: MobileLibraryStore!

    override func setUp() async throws {
        cacheDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("SonoKeepTagUndo-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: cacheDirectory, withIntermediateDirectories: true)
        database = try LibraryDatabase.inMemory()
        let suite = "audio.sonokeep.tests.\(UUID().uuidString)"
        store = MobileLibraryStore(
            database: database,
            artworkCache: MobileArtworkCache(cacheDirectory: cacheDirectory, database: database),
            userDefaults: UserDefaults(suiteName: suite)
        )
    }

    override func tearDown() async throws {
        store = nil
        database = nil
        try? FileManager.default.removeItem(at: cacheDirectory)
    }

    private func song(_ title: String, album: String = "Harbour", number: Int = 1, year: Int? = nil) -> Track {
        Track(
            filePath: "/Music/\(album)/\(title).flac",
            durationSeconds: 200,
            title: title,
            artists: ["Ida"],
            album: album,
            trackNumber: number,
            year: year
        )
    }

    private func load(_ songs: [Track]) async throws {
        try await database.upsertTracks(songs)
        await store.reload()
    }

    // MARK: - Playlists and saved queues

    func testSongsInThePlaylistCanBeLeftOut() async throws {
        let songs = (1...3).map { song("Song \($0)", number: $0) }
        try await load(songs)
        let ids = songs.map(\.id)
        let playlist = try await store.createManualPlaylist(name: "Road", trackIDs: [ids[0], ids[1]])
        XCTAssertEqual(store.songsAlready(inManualPlaylist: playlist.id, of: [ids[1], ids[2]]), 1)
        XCTAssertEqual(store.songsAlready(inManualPlaylist: playlist.id, of: [ids[2]]), 0)

        try await store.addTracks([ids[1], ids[2]], toManualPlaylist: playlist.id, at: .bottom, leavingOutExisting: true)
        XCTAssertEqual(store.manualPlaylist(by: playlist.id)?.trackIDs, ids)
        try await store.addTracks([ids[0]], toManualPlaylist: playlist.id, at: .top)
        XCTAssertEqual(store.manualPlaylist(by: playlist.id)?.trackIDs, [ids[0]] + ids, "Add Anyway still adds it again")
    }

    func testASavedQueueDeletedDuringAReloadStaysDeleted() async throws {
        let songs = (1...300).map { song("Song \($0)", number: $0) }
        try await load(songs)
        for round in 0..<6 {
            let queue = SavedQueue(name: "Evening", trackIDs: [songs[0].id])
            try await database.upsertSavedQueue(queue)
            await store.reload()
            XCTAssertEqual(store.savedQueues.map(\.id), [queue.id])

            let refresh = Task { await store.reload() }
            try await Task.sleep(for: .milliseconds(round * 4))
            await store.deleteSavedQueue(id: queue.id)
            await refresh.value
            XCTAssertTrue(store.savedQueues.isEmpty, "Round \(round)")
        }
    }
}

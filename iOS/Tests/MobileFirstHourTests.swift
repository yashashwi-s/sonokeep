import SonoKeepCore
import XCTest
@testable import SonoKeep

/// What somebody looks for in the first hour who comes from another player for their own files.
@MainActor
final class MobileFirstHourTests: XCTestCase {
    private var folder: URL!
    private var defaults: UserDefaults!
    private var suite = ""

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("first-hour-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        suite = "first-hour-\(UUID().uuidString)"
        defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    }

    override func tearDown() async throws {
        defaults.removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: folder)
    }

    // MARK: - The chosen order

    func testTheOrderOfSongsAndAlbumsIsStillThereTheNextTime() {
        XCTAssertEqual(RememberedSongOrder.load(from: defaults), RememberedSongOrder(sort: .title, ascending: true))
        XCTAssertEqual(RememberedAlbumOrder.load(from: defaults), .artist)

        RememberedSongOrder(sort: .recentlyAdded, ascending: false).save(to: defaults)
        RememberedAlbumOrder.save(.yearNewest, to: defaults)
        XCTAssertEqual(RememberedSongOrder.load(from: defaults), RememberedSongOrder(sort: .recentlyAdded, ascending: false))
        XCTAssertEqual(RememberedAlbumOrder.load(from: defaults), .yearNewest)
    }

    func testAnOrderThisVersionDoesNotKnowIsTheUsualOne() {
        defaults.set("byMoonPhase", forKey: "audio.sonokeep.songs.sortOption.v1")
        defaults.set("byMoonPhase", forKey: "audio.sonokeep.albumsGrid.sortOption.v1")
        XCTAssertEqual(RememberedSongOrder.load(from: defaults), RememberedSongOrder(sort: .title, ascending: true))
        XCTAssertEqual(RememberedAlbumOrder.load(from: defaults), .artist)
    }

    // MARK: - Several songs at once

    private func makeStore(_ songs: [Track]) async throws -> MobileLibraryStore {
        let database = try LibraryDatabase.inMemory()
        try await database.upsertTracks(songs)
        let store = MobileLibraryStore(
            database: database,
            artworkCache: MobileArtworkCache(cacheDirectory: folder, database: database),
            userDefaults: defaults
        )
        await store.reload()
        return store
    }

    private func song(_ title: String, artist: String = "Tess Arden", album: String = "Low Tide", number: Int? = nil) -> Track {
        Track(filePath: "/Music/\(title).flac", format: .flac, title: title, artists: [artist], album: album, trackNumber: number)
    }

    func testMarkedSongsGoToTheQueueInTheOrderOfTheList() async throws {
        let list = [song("One"), song("Two"), song("Three"), song("Four")]
        let store = try await makeStore(list)
        var next: [String] = []
        var last: [String] = []
        store.onEnqueueNext = { next = $0.map(\.title) }
        store.onEnqueueLast = { last = $0.map(\.title) }

        let marked = MarkedSongsMenuContent.songs(marked: [list[3].id, list[0].id, list[2].id, UUID()], in: list)
        store.playNext(marked)
        store.addToQueue(marked)
        XCTAssertEqual(next, ["One", "Three", "Four"])
        XCTAssertEqual(last, ["One", "Three", "Four"])
    }
}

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

    // MARK: - A playlist sorted by name

    func testAPlaylistIsShownByNameAndKeepsItsOwnOrder() async throws {
        var wind = song("Wind", artist: "Ada Moor", album: "Low Tide", number: 2)
        var harbour = song("Harbour", artist: "Tess Arden", album: "Low Tide", number: 1)
        wind.albumArtists = ["Low Tide Players"]
        harbour.albumArtists = ["Low Tide Players"]
        let bell = song("Bell", artist: "Mira Holt", album: "Zenith", number: 1)
        let store = try await makeStore([wind, harbour, bell])
        // Wind is in the playlist twice.
        let list = try await store.createManualPlaylist(name: "Mix", trackIDs: [wind.id, bell.id, wind.id, harbour.id])
        let rows = list.trackIDs.enumerated().map { (position: $0.offset, id: $0.element) }

        func shown(_ sort: MobileSongSortOption) -> [Int] {
            let tracks = list.trackIDs.compactMap { store.track(by: $0) }
            let ids = PlaylistSongOrder.sortedIDs(of: tracks, by: sort, names: store.songNameOrder)
            return PlaylistSongOrder.arrange(rows, as: ids, id: { $0.id }).map { $0.position }
        }
        XCTAssertEqual(shown(.title), [1, 3, 0, 2])
        XCTAssertEqual(shown(.artist), [0, 2, 1, 3])
        XCTAssertEqual(shown(.album), [3, 0, 2, 1], "By album, and in it by the number of the song")

        // The row of Harbour stands second when sorted by title. Taking it out must take Harbour out, not Bell.
        let queue = PlaylistEditQueue()
        queue.add(.remove(IndexSet(integer: shown(.title)[1])), visibleSlots: [0, 1, 2, 3],
                  base: list.trackIDs, playlistID: list.id, store: store)
        await queue.saving?.value
        XCTAssertEqual(store.manualPlaylist(by: list.id)?.trackIDs, [wind.id, bell.id, wind.id])
    }

    func testASongAddedAfterTheSortingIsNotLeftOut() {
        let a = UUID(), b = UUID(), c = UUID()
        XCTAssertEqual(PlaylistSongOrder.arrange([a, b, c], as: [c, a], id: { $0 }), [c, a, b])
        XCTAssertEqual(PlaylistSongOrder.arrange([a], as: [c, a], id: { $0 }), [a], "And one that is gone leaves no gap")
    }

    func testEveryPlaylistRemembersItsOwnOrder() {
        let one = UUID(), two = UUID()
        XCTAssertNil(PlaylistSongOrder.load(for: one, from: defaults))
        PlaylistSongOrder.save(.artist, for: one, to: defaults)
        XCTAssertEqual(PlaylistSongOrder.load(for: one, from: defaults), .artist)
        XCTAssertNil(PlaylistSongOrder.load(for: two, from: defaults))
        PlaylistSongOrder.save(nil, for: one, to: defaults)
        XCTAssertNil(PlaylistSongOrder.load(for: one, from: defaults))
    }

    // MARK: - Filling one playlist song by song

    func testThePlaylistsUsedLastComeFirstWhenThereAreMany() {
        let many = (1...9).map { ManualPlaylist(name: "List \($0)") }
        XCTAssertTrue(RecentPlaylists.offered(from: many, defaults: defaults).isEmpty)
        for index in [0, 4, 6, 8, 4] { RecentPlaylists.used(many[index].id, defaults: defaults) }
        XCTAssertEqual(RecentPlaylists.offered(from: many, defaults: defaults).map(\.name), ["List 5", "List 9", "List 7"])

        let few = Array(many.prefix(8))
        XCTAssertTrue(RecentPlaylists.offered(from: few, defaults: defaults).isEmpty, "A short list needs no second one")
        let withoutFive = many.filter { $0.name != "List 5" } + [ManualPlaylist(name: "New")]
        XCTAssertEqual(RecentPlaylists.offered(from: withoutFive, defaults: defaults).map(\.name), ["List 9", "List 7"])
    }
}

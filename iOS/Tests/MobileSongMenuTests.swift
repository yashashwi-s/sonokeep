import SonoKeepCore
import XCTest
@testable import SonoKeep

/// What the menu of a song leads to.
@MainActor
final class MobileSongMenuTests: XCTestCase {
    private var folder: URL!

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("song-menu-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: folder)
    }

    private func makeStore(_ songs: [Track]) async throws -> MobileLibraryStore {
        let database = try LibraryDatabase.inMemory()
        try await database.upsertTracks(songs)
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "song-menu-\(UUID().uuidString)"))
        let store = MobileLibraryStore(
            database: database,
            artworkCache: MobileArtworkCache(cacheDirectory: folder, database: database),
            userDefaults: defaults
        )
        await store.reload()
        return store
    }

    func testASongLeadsToItsAlbumAndItsArtist() async throws {
        let song = Track(
            filePath: "/Music/Low Tide/Harbour.flac", format: .flac, title: "Harbour",
            artists: ["Tess Arden"], album: "Low Tide", albumArtists: ["Tess Arden"]
        )
        let store = try await makeStore([song])

        let album = try XCTUnwrap(store.album(containing: song.id))
        XCTAssertEqual(SongPage.albumPage(of: song, in: store), .album(album.id))

        guard case .artist(let key)? = SongPage.artistPage(of: song, in: store) else {
            return XCTFail("The song has an artist page")
        }
        XCTAssertEqual(store.artist(byNormalizedKey: key)?.name, "Tess Arden")
    }

    func testOnlyFilesOnThisDeviceAreShared() {
        let local = Track(filePath: "/Music/Harbour.flac", format: .flac, title: "Harbour")
        XCTAssertEqual(ShareSongFileButton.file(of: local)?.path, "/Music/Harbour.flac")
        let elsewhere = Track(filePath: "https://music.example/stream?id=1", format: .flac, title: "Harbour")
        XCTAssertNil(ShareSongFileButton.file(of: elsewhere))
        let part = Track(filePath: "/Music/Album.flac", format: .flac, cueStartSeconds: 200, title: "Second")
        XCTAssertNil(ShareSongFileButton.file(of: part), "It would share the whole album")
    }
}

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
}

import SonoKeepAudio
import SonoKeepCore
import SwiftUI
import XCTest
@testable import SonoKeep

/// The first day with the app: sample songs, pages opened from Home and Search, everything deleted again.
final class MobileRound9StartTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
        try super.tearDownWithError()
    }

    @MainActor
    private func makeRoom(_ db: LibraryDatabase) -> (room: MobileListeningFlightCoordinator, importer: MobileImportManager) {
        let music = root.appendingPathComponent("Music", isDirectory: true)
        let importer = MobileImportManager(
            database: db,
            musicDirectoryURL: music,
            artworkCacheDirectoryURL: root.appendingPathComponent("Artwork", isDirectory: true),
            shareInboxDirectoryURL: root.appendingPathComponent("Inbox", isDirectory: true),
            linkedFoldersStore: LinkedFoldersStore(storageURL: root.appendingPathComponent("Links.json")),
            preferredWiFiPort: 0
        )
        let player = MobilePlaybackController(database: db, musicDirectoryURL: music, enableSystemIntegration: false)
        return (MobileListeningFlightCoordinator(player: player, importer: importer), importer)
    }

    @MainActor
    func testSampleSongsStillArriveWhenTheirPageIsLeft() async throws {
        let db = try LibraryDatabase.inMemory()
        let (room, _) = makeRoom(db)
        await room.prepare()
        let kept = expectation(description: "The songs were added")
        room.startKeeping { kept.fulfill() }
        for _ in 0..<500 where room.phase != .keeping { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(room.phase, .keeping)
        room.leave() // another tab
        await fulfillment(of: [kept], timeout: 120)
        let count = try await db.fetchTrackCount()
        XCTAssertEqual(count, 7)

        // Nobody was in the room at the end. It has to open again.
        await room.prepare()
        XCTAssertEqual(room.phase, .ready)
        room.leave()
        XCTAssertEqual(room.phase, .idle)
    }

    @MainActor
    func testStopEndsAddingFromAnyPageAndSaysSo() async throws {
        let db = try LibraryDatabase.inMemory()
        let (room, importer) = makeRoom(db)
        await room.prepare()
        room.startKeeping { XCTFail("Nothing was kept") }
        for _ in 0..<500 where room.phase != .keeping { try await Task.sleep(for: .milliseconds(10)) }
        room.leave()
        room.stopKeeping()
        for _ in 0..<3000 where room.phase == .keeping { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(room.phase, .ready)
        let count = try await db.fetchTrackCount()
        XCTAssertEqual(count, 0)
        XCTAssertEqual(importer.lastImportSummary, String(localized: "Stopped before the end."))
    }

    @MainActor
    func testSampleSongsStayOpenWhenTheFirstSongsArrive() {
        let presentation = MobileScenePresentationState()
        XCTAssertTrue(presentation.showsEmptyLibraryPage(isLoaded: true, isEmpty: true))
        XCTAssertFalse(presentation.showsEmptyLibraryPage(isLoaded: false, isEmpty: true))
        presentation.showingListeningRoom = true
        XCTAssertTrue(presentation.showsEmptyLibraryPage(isLoaded: true, isEmpty: false))
        presentation.showingListeningRoom = false // Done
        XCTAssertFalse(presentation.showsEmptyLibraryPage(isLoaded: true, isEmpty: false))
    }

    /// A page opened from Home or Search stays open when an iPad window gets narrow: the Library tab does not know
    /// `LibraryPage`, so the page has to take its place there under the name every stack knows.
    func testPageFromHomeMovesToTheNarrowLayout() {
        let wide = NavigationPath([LibraryPage(route: .album("a"))])
        XCTAssertEqual(wide.showing(.album("a")), NavigationPath([IPadPageRoute.album("a")]))
        XCTAssertEqual(wide.showing(.artist("b")), NavigationPath([IPadPageRoute.artist("b")]))
    }

    @MainActor
    func testResultOfAnImportGoesWithTheLastSong() async throws {
        let db = try LibraryDatabase.inMemory()
        let (_, importer) = makeRoom(db)
        await importer.importSampleMusic()
        XCTAssertNotNil(importer.lastImportSummary)
        importer.forgetLastResult()
        XCTAssertNil(importer.lastImportSummary)
        XCTAssertNil(importer.lastRefusalMessage)
        XCTAssertNotNil(importer.latestReceipt) // "Latest Import" on Add Music has its date and stays
    }
}

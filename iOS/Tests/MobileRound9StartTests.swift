import SQLite3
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
        XCTAssertEqual(wide.showing(.artist("b")).count, 2, "Back leads to the album")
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

    /// Everything was removed to get the room back, and the covers stayed on the phone for good.
    @MainActor
    func testCoversGoWithTheLastSong() async throws {
        let db = try LibraryDatabase.inMemory()
        let (_, importer) = makeRoom(db)
        await importer.importSampleMusic()
        let songs = try await db.fetchAllTracks()
        let cover = try XCTUnwrap(songs.compactMap(\.artworkHash).first)

        await importer.giveBackRoomOfEmptyLibrary()
        let isThereWithItsSong = try await db.hasArtwork(hash: cover)
        XCTAssertTrue(isThereWithItsSong)

        try await db.deleteTracks(ids: songs.map(\.id))
        importer.isSyncing = { true } // the covers of songs on their way from the Mac are there already
        await importer.giveBackRoomOfEmptyLibrary()
        let isThereDuringASync = try await db.hasArtwork(hash: cover)
        XCTAssertTrue(isThereDuringASync)

        importer.isSyncing = { false }
        await importer.giveBackRoomOfEmptyLibrary()
        let isStillThere = try await db.hasArtwork(hash: cover)
        XCTAssertFalse(isStillThere)
    }

    /// A second of a quiet square wave.
    private func writeSong(_ name: String, in directory: URL) throws {
        let frames = 8_000
        var file = Data()
        func text(_ value: String) { file.append(contentsOf: Array(value.utf8)) }
        func number<T: FixedWidthInteger>(_ value: T) {
            withUnsafeBytes(of: value.littleEndian) { file.append(contentsOf: $0) }
        }
        text("RIFF"); number(UInt32(36 + frames * 2)); text("WAVE")
        text("fmt "); number(UInt32(16)); number(UInt16(1)); number(UInt16(1))
        number(UInt32(8_000)); number(UInt32(16_000)); number(UInt16(2)); number(UInt16(16))
        text("data"); number(UInt32(frames * 2))
        for frame in 0..<frames { number(Int16((frame / 10) % 2 == 0 ? 2_000 : -2_000)) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try file.write(to: directory.appendingPathComponent(name))
    }

    @MainActor
    func testAFolderThatCouldNotBeUnlinkedStaysAndSaysSo() async throws {
        let drive = root.appendingPathComponent("Drive", isDirectory: true)
        try writeSong("One.wav", in: drive)
        let url = root.appendingPathComponent("library.sqlite")
        let db = try LibraryDatabase(url: url)
        let (_, importer) = makeRoom(db)
        await importer.importFileURLs([drive], linkFolderIfPossible: true)
        let folder = try XCTUnwrap(importer.linkedFolders.first)

        var handle: OpaquePointer?
        XCTAssertEqual(sqlite3_open(url.path, &handle), SQLITE_OK)
        let connection = try XCTUnwrap(handle)
        defer { sqlite3_close(connection) }
        let refuse = "CREATE TRIGGER no_delete BEFORE DELETE ON tracks BEGIN SELECT RAISE(ABORT,'full'); END;"
        XCTAssertEqual(sqlite3_exec(connection, refuse, nil, nil, nil), SQLITE_OK)

        await importer.unlinkFolder(id: folder.id)
        XCTAssertEqual(importer.linkedFolders.map(\.id), [folder.id])
        XCTAssertEqual(importer.lastImportSummary, String(localized: "Couldn’t save to the library."))

        XCTAssertEqual(sqlite3_exec(connection, "DROP TRIGGER no_delete;", nil, nil, nil), SQLITE_OK)
        await importer.unlinkFolder(id: folder.id)
        XCTAssertTrue(importer.linkedFolders.isEmpty)
        let count = try await db.fetchTrackCount()
        XCTAssertEqual(count, 0)
        XCTAssertNil(importer.lastImportSummary)
    }
}

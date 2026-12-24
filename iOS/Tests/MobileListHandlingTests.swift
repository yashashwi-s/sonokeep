import SonoKeepCore
import SwiftUI
import XCTest
@testable import SonoKeep

/// What a person does with the rows of the library: change a playlist, swipe, use the arrow keys.
@MainActor
final class MobileListHandlingTests: XCTestCase {
    private var folder: URL!

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("lists-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: folder)
    }

    private func makeStore(_ songs: [Track]) async throws -> MobileLibraryStore {
        let database = try LibraryDatabase.inMemory()
        try await database.upsertTracks(songs)
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "lists-\(UUID().uuidString)"))
        let store = MobileLibraryStore(
            database: database,
            artworkCache: MobileArtworkCache(cacheDirectory: folder, database: database),
            userDefaults: defaults
        )
        await store.reload()
        return store
    }

    private func song(_ title: String) -> Track {
        Track(filePath: "/Music/\(title).flac", format: .flac, title: title, artists: ["Tess Arden"], album: "Low Tide")
    }

    // MARK: - Changing a playlist

    func testARowDeletedWhileAMoveIsBeingSavedIsDeleted() async throws {
        let a = song("One"), b = song("Two"), c = song("Three")
        let store = try await makeStore([a, b, c])
        let missing = UUID()
        let list = try await store.createManualPlaylist(name: "Mix", trackIDs: [a.id, missing, b.id, c.id])
        let slots = [0, 2, 3]
        let queue = PlaylistEditQueue()

        // The third song goes to the top, and at once the second row, now the first song, is taken out.
        queue.add(.move(IndexSet(integer: 2), to: 0), visibleSlots: slots, base: list.trackIDs, playlistID: list.id, store: store)
        let moved = try XCTUnwrap(queue.trackIDs)
        XCTAssertEqual(moved, [c.id, missing, a.id, b.id])
        queue.add(.remove(IndexSet(integer: 1)), visibleSlots: slots, base: moved, playlistID: list.id, store: store)
        XCTAssertEqual(queue.trackIDs, [c.id, missing, b.id], "The row is gone at once")

        await queue.saving?.value
        XCTAssertNil(queue.failure)
        XCTAssertNil(queue.trackIDs)
        XCTAssertEqual(store.manualPlaylist(by: list.id)?.trackIDs, [c.id, missing, b.id])
    }

    func testAChangeThatCannotBeSavedIsTakenBackAndSaid() async throws {
        let a = song("One"), b = song("Two")
        let store = try await makeStore([a, b])
        let list = try await store.createManualPlaylist(name: "Mix", trackIDs: [a.id, b.id])
        let queue = PlaylistEditQueue()

        queue.add(.remove(IndexSet(integer: 0)), visibleSlots: [0, 1], base: [b.id, a.id], playlistID: list.id, store: store)
        await queue.saving?.value
        XCTAssertNotNil(queue.failure)
        XCTAssertNil(queue.trackIDs)
        XCTAssertEqual(store.manualPlaylist(by: list.id)?.trackIDs, [a.id, b.id])
    }

    // MARK: - Swipes

    func testAChosenSwipeDoesWhatItSays() async throws {
        let one = song("One")
        let store = try await makeStore([one])
        var next: [UUID] = [], last: [UUID] = []
        store.onEnqueueNext = { next = $0.map(\.id) }
        store.onEnqueueLast = { last = $0.map(\.id) }
        var forPlaylist: [UUID] = [], forTags: [UUID] = []

        for action in MobileSongSwipeAction.allCases {
            action.perform(
                on: one, store: store, reduceMotion: true,
                addToPlaylist: { forPlaylist = $0 },
                editTags: { forTags = $0.map(\.id) }
            )
        }
        XCTAssertEqual(next, [one.id])
        XCTAssertEqual(last, [one.id])
        XCTAssertEqual(forPlaylist, [one.id])
        XCTAssertEqual(forTags, [one.id])
        for _ in 0..<200 where store.track(by: one.id)?.isLoved != true {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(store.track(by: one.id)?.isLoved, true)
    }

    func testTheHeartSwipeSaysWhatItWillDo() {
        XCTAssertNotEqual(MobileSongSwipeAction.toggleLove.label(loved: true), MobileSongSwipeAction.toggleLove.label(loved: false))
        XCTAssertEqual(MobileSongSwipeAction.playNext.label(loved: true), MobileSongSwipeAction.playNext.title)
    }

    // MARK: - Arrow keys

    private func row(_ current: Int?, _ key: KeyEquivalent, count: Int = 8, columns: Int = 1, start: Int? = nil) -> Int? {
        MobileRowKeyStep.row(after: current, start: start, key: key, count: count, columns: columns)
    }

    func testArrowKeysWalkThroughAList() {
        XCTAssertEqual(row(nil, .downArrow), 0)
        XCTAssertEqual(row(nil, .downArrow, start: 5), 5, "The song that plays comes first")
        XCTAssertEqual(row(nil, .upArrow, start: 50), 7)
        XCTAssertEqual(row(0, .downArrow), 1)
        XCTAssertEqual(row(1, .upArrow), 0)
        XCTAssertEqual(row(0, .upArrow), 0)
        XCTAssertEqual(row(7, .downArrow), 7)
        XCTAssertNil(row(3, .rightArrow), "Left and right mean nothing in a list")
        XCTAssertNil(row(nil, .downArrow, count: 0))
    }

    func testArrowKeysWalkThroughAGrid() {
        // Three columns, eight albums: the last row holds two.
        XCTAssertEqual(row(1, .downArrow, columns: 3), 4)
        XCTAssertEqual(row(5, .downArrow, columns: 3), 7, "Below the third column the last row is empty")
        XCTAssertEqual(row(6, .downArrow, columns: 3), 6)
        XCTAssertEqual(row(4, .upArrow, columns: 3), 1)
        XCTAssertEqual(row(2, .rightArrow, columns: 3), 3)
        XCTAssertEqual(row(0, .leftArrow, columns: 3), 0)
        XCTAssertEqual(row(7, .rightArrow, columns: 3), 7)
    }

    // MARK: - Plain answers

    func testTheResultOfTheMusicAppImportIsSaidOnce() {
        XCTAssertNil(ImportHubView.generalSummary("12 songs added.", shownBelow: "12 songs added."))
        XCTAssertEqual(ImportHubView.generalSummary("3 files added.", shownBelow: "12 songs added."), "3 files added.")
        XCTAssertEqual(ImportHubView.generalSummary("3 files added.", shownBelow: nil), "3 files added.")
        XCTAssertNil(ImportHubView.generalSummary("", shownBelow: nil))
    }

    func testReadingTheCoversCountsToTheEnd() async throws {
        let songs = (1...6).map { number in
            Track(filePath: "/Music/\(number)/Song.flac", format: .flac, title: "Song", artists: ["Tess Arden"], album: "Album \(number)")
        }
        let store = try await makeStore(songs)
        let albums = store.groupedAlbums
        XCTAssertEqual(albums.count, 6)
        let counter = MobileArchiveProgress()
        var seen: [Int] = []
        await MobileArchiveIndex.scan(albums, database: store.database, cache: store.artworkCache,
                                      progress: { done, total in
                                          counter.show(done, of: total)
                                          seen.append(done)
                                      }) { _, _ in }
        XCTAssertEqual(seen, [0, 4, 6])
        XCTAssertEqual(counter.done, 6)
        XCTAssertEqual(counter.total, 6)
    }

    func testAPageDoesNotOfferToOpenItself() async throws {
        let one = song("One")
        let store = try await makeStore([one])
        let album = try XCTUnwrap(store.album(containing: one.id))
        let artist = try XCTUnwrap(store.artists.first)
        // The keys the lists open these pages with are the ones the song menu compares.
        XCTAssertEqual(SongPageOpener(current: .album(album.id)).current, SongPage.albumPage(of: one, in: store))
        XCTAssertEqual(SongPageOpener(current: .artist(artist.id)).current, SongPage.artistPage(of: one, in: store))
    }
}

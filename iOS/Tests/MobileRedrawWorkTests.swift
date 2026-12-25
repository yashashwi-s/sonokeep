import SonoKeepCore
import XCTest
@testable import SonoKeep

/// Pages remember what they worked out about a long list, because they are drawn again at every play and pause.
/// These tests compare what they remember with the plain way, also after each kind of change.
@MainActor
final class MobileRedrawWorkTests: XCTestCase {
    private nonisolated static func songs(_ count: Int) -> [Track] {
        (0..<count).map { index in
            Track(
                filePath: "/Music/\(index / 50)/\(index).flac",
                dateAdded: Date(timeIntervalSince1970: Double(index) * 60),
                format: .flac,
                durationSeconds: Double(100 + index % 300),
                isLossless: true,
                title: "Song \((index * 7) % count)",
                artists: ["Artist \(index / 40)"],
                album: "Album \(index / 10)",
                trackNumber: index % 10 + 1,
                rating: (index % 6) * 20,
                playCount: index % 11,
                isLoved: index % 13 == 0
            )
        }
    }

    // MARK: - Sync scope

    func testTheAlbumsOfTheSyncScopeFollowTheWordsAndTheLibrary() {
        let first = AlbumGrouper.group(tracks: Self.songs(400))
        let second = AlbumGrouper.group(tracks: Self.songs(900))
        XCTAssertGreaterThan(second.count, first.count)
        let page = ScopeAlbumMatches()
        func check(_ albums: [GroupedAlbum], _ query: String) {
            let plain = albums.filter {
                query.isEmpty || $0.title.localizedCaseInsensitiveContains(query)
                    || $0.albumArtist.localizedCaseInsensitiveContains(query)
            }
            XCTAssertEqual(page.albums(albums, matching: " \(query) ").map(\.id), plain.map(\.id), query)
        }
        for query in ["", "album 1", "album 1", "ARTIST 2", "nothing like it", ""] { check(first, query) }
        check(first, "album 1")
        check(second, "album 1")
        check(Array(second.reversed()), "album 1")
        check([], "album 1")
        check(first, "album 1")
    }

    func testTheArtistsOfTheSyncScopeFollowEveryChoiceAndTheLibrary() {
        let page = ScopeArtistNames()
        func check(_ artists: [String], _ chosen: Set<String>, _ query: String, _ place: String) {
            let all = Set(artists).union(chosen).sorted { $0.localizedStandardCompare($1) == .orderedAscending }
            let plain = all.filter { query.isEmpty || $0.localizedCaseInsensitiveContains(query) }
            XCTAssertEqual(page.names(in: artists, chosen: chosen, matching: query), plain, place)
        }
        let artists = (0..<300).map { "Artist \($0)" }
        check(artists, [], "", "At the start")
        check(artists, ["Artist 7"], "", "One of the library chosen")
        check(artists, ["Artist 7"], "artist 1", "With words")
        check(artists, ["Artist 7", "Artist 1b"], "artist 1", "A name the library does not know")
        check(artists, ["Artist 7"], "artist 1", "Taken away again")
        check(artists, ["Zoë"], "zo", "Other words and another name")
        check(artists, ["Zoë"], "", "Without words")
        check(Array(artists.prefix(20)), ["Zoë"], "", "A smaller library")
        check(Array(artists.prefix(20)), ["Zoë", "Artist 200"], "artist 2", "A chosen name left the library")
        check(artists + ["Artist 5", "Björk"], ["Zoë"], "", "Not in order, and one name twice")
        check([], [], "", "Nothing")
    }

    // MARK: - The queue on iPad

    private func makePlayer() throws -> MobilePlaybackController {
        let suite = "redraw-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }
        return MobilePlaybackController(
            database: try LibraryDatabase(inMemory: true),
            engine: MobileAudioEngine(enableAudioSession: false),
            musicDirectoryURL: FileManager.default.temporaryDirectory,
            userDefaults: defaults, enableSystemIntegration: false
        )
    }

    func testTheRowsOfTheQueueFollowEveryChange() async throws {
        let player = try makePlayer()
        defer { player.stopPlayback() }
        let list = Self.songs(300)
        let page = IPadDefaultUpNextPanel.QueueRows()
        func check(_ place: String) {
            let state = IPadNowPlayingState(from: player)
            XCTAssertNotNil(state.markOfQueue, place)
            let plain = IPadDefaultUpNextPanel.rows(for: player.queue)
            for _ in 0..<2 {
                let rows = page.rows(for: state)
                XCTAssertEqual(rows.map(\.id), plain.map(\.id), place)
                XCTAssertEqual(rows.map(\.index), plain.map(\.index), place)
            }
        }
        check("Empty")
        await player.play(tracks: list, startingAt: 3)
        check("At the start")
        player.moveQueueItem(from: [10], to: 200)
        check("After a move: as many songs as before")
        player.removeQueueItem(at: [20])
        check("After a song was removed")
        player.undoLastQueueMutation()
        check("After Undo")
        player.enqueueNext([list[0], list[0]])
        check("The same song three times")
        var changed = list[5]
        changed.rating = 60
        player.syncUpdatedTracks([changed])
        check("After a rating")
        player.clearQueue()
        check("Cleared")
    }

    func testRowsAreOnlyRememberedForAQueueThatIsKnown() async throws {
        let list = Self.songs(6)
        let page = IPadDefaultUpNextPanel.QueueRows()
        let one = IPadNowPlayingState(queue: list)
        let other = IPadNowPlayingState(queue: Array(list.reversed()))
        XCTAssertNil(one.markOfQueue)
        XCTAssertEqual(page.rows(for: one).map(\.id.track), list.map(\.id))
        XCTAssertEqual(page.rows(for: other).map(\.id.track), list.reversed().map(\.id))

        let player = try makePlayer()
        defer { player.stopPlayback() }
        await player.play(tracks: list, startingAt: 0)
        var state = IPadNowPlayingState(from: player)
        XCTAssertEqual(page.rows(for: state).map(\.id.track), list.map(\.id))
        XCTAssertNil(state.withoutQueue(revision: player.queueRevision).markOfQueue)
        state.queue = Array(list.reversed())
        XCTAssertNil(state.markOfQueue, "Somebody else's songs")
        XCTAssertEqual(page.rows(for: state).map(\.id.track), list.reversed().map(\.id))

        let second = try makePlayer()
        defer { second.stopPlayback() }
        await second.play(tracks: Array(list.reversed()), startingAt: 0)
        XCTAssertEqual(page.rows(for: IPadNowPlayingState(from: second)).map(\.id.track), list.reversed().map(\.id))
    }

    // MARK: - The queue on iPhone

    func testTheQueuePageNoticesEveryOtherOrderAndNoHeart() async throws {
        let player = try makePlayer()
        defer { player.stopPlayback() }
        let list = Self.songs(120)
        let order = QueueOrder()
        var ids = player.queue.map(\.id)
        var revision = player.queueRevision
        _ = order.isNew(player.queue)
        func check(_ place: String, isNew: Bool) {
            let now = player.queue.map(\.id)
            XCTAssertEqual(now != ids, isNew, place)
            // The page is only asked when this number changes.
            XCTAssertNotEqual(player.queueRevision, revision, place)
            XCTAssertEqual(order.isNew(player.queue), isNew, place)
            ids = now
            revision = player.queueRevision
        }
        await player.play(tracks: list, startingAt: 3)
        check("Other songs", isNew: true)
        player.moveQueueItem(from: [10], to: 60)
        check("Another order", isNew: true)
        var changed = list[5]
        changed.isLoved.toggle()
        player.syncUpdatedTracks([changed])
        check("A heart", isNew: false)
        player.enqueueLast([list[0]])
        check("One more", isNew: true)
        player.removeQueueItem(at: [30])
        check("One less", isNew: true)
        player.clearQueue()
        check("Cleared", isNew: true)
    }
}

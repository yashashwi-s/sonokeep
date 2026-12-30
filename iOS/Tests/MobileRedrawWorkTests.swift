import SonoKeepAudio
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

    // MARK: - Playlists

    private func makeStore(_ songs: [Track]) async throws -> MobileLibraryStore {
        let database = try LibraryDatabase.inMemory()
        try await database.upsertTracks(songs)
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("redraw-\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        let suite = "redraw-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }
        let store = MobileLibraryStore(
            database: database,
            artworkCache: MobileArtworkCache(cacheDirectory: folder, database: database),
            userDefaults: defaults
        )
        await store.reload()
        return store
    }

    func testThePageOfAPlaylistFollowsEveryChange() async throws {
        let songs = Self.songs(400)
        let store = try await makeStore(songs)
        let page = PlaylistPageRows()
        // Some songs are in it twice, and one is not on this device.
        let ids = songs.prefix(200).map(\.id) + [UUID()] + songs.prefix(40).map(\.id)
        let id = try await store.createManualPlaylist(name: "Long", trackIDs: ids).id

        func check(_ place: String, trackIDs edited: [UUID]? = nil) throws {
            let trackIDs = try edited ?? XCTUnwrap(store.manualPlaylist(by: id)).trackIDs
            let slots = trackIDs.indices.filter { store.track(by: trackIDs[$0]) != nil }
            let plain = slots.compactMap { store.track(by: trackIDs[$0]) }
            let sorted = PlaylistSongOrder.sortedIDs(of: plain, by: .title, names: store.songNameOrder)
            let arranged = PlaylistSongOrder.arrange(plain, as: sorted, id: \.id)
            for _ in 0..<2 {
                let content = page.content(of: trackIDs, version: store.songsVersion) { store.sharedSong(by: $0) }
                XCTAssertEqual(content.rows.map(\.track), plain, place)
                XCTAssertEqual(content.songs.map(\.song), plain, place)
                XCTAssertEqual(content.songIDs, plain.map(\.id), place)
                XCTAssertEqual(content.slots, slots, place)
                XCTAssertEqual(content.rows.map(\.slot), slots, place)
                XCTAssertEqual(content.rows.map(\.position), Array(plain.indices), place)
                XCTAssertEqual(Set(content.rows.map(\.id)).count, plain.count, place)
                XCTAssertEqual(content.seconds, plain.reduce(0) { $0 + $1.effectiveDurationSeconds }, accuracy: 0.001, place)
                XCTAssertEqual(page.rows(as: sorted).map(\.track), arranged, place)
                XCTAssertEqual(page.rows(as: []).map(\.track), plain, place)
            }
        }
        try check("At the start")
        store.applySurgicalTrackPatches(trackIDs: [ids[3]]) { $0.rating = 100 }
        try check("After a rating")
        await store.setLoved(true, for: [ids[4]])
        try check("After a heart")
        try check("While a move is being saved", trackIDs: Array(ids.reversed()))
        try await store.moveTracks(from: [0], to: 20, inManualPlaylist: id)
        try check("After a move")
        try await store.removeTracks(at: [5], fromManualPlaylist: id)
        try check("After a song was taken out")
        try await store.addTracks([ids[0], songs[300].id], toManualPlaylist: id)
        try check("After songs were added")
        try await store.deleteTracks(ids: [ids[7]])
        XCTAssertNil(store.track(by: ids[7]))
        try check("After a song left the library")
    }

    func testTheRowsOfThePlaylistsFollowEveryChange() async throws {
        let songs = Self.songs(120)
        let store = try await makeStore(songs)
        let long = try await store.createManualPlaylist(name: "Long", trackIDs: [UUID()] + songs.map(\.id)).id
        let short = try await store.createManualPlaylist(name: "Short", trackIDs: [songs[2].id, songs[2].id]).id
        let empty = try await store.createManualPlaylist(name: "Empty").id

        func check(_ place: String) throws {
            for id in [long, short, empty] {
                let playlist = try XCTUnwrap(store.manualPlaylist(by: id))
                let plain = playlist.trackIDs.compactMap { store.track(by: $0) }
                for _ in 0..<2 {
                    let shown = store.manualPlaylistSummary(for: playlist)
                    XCTAssertEqual(shown.localCount, plain.count, "\(place): \(playlist.name)")
                    XCTAssertEqual(shown.coverTrack, plain.first, "\(place): \(playlist.name)")
                }
            }
        }
        try check("At the start")
        store.applySurgicalTrackPatches(trackIDs: [songs[0].id, songs[2].id]) { $0.artworkHash = "another cover" }
        XCTAssertEqual(store.track(by: songs[0].id)?.artworkHash, "another cover")
        try check("After another cover")
        try await store.addTracks([songs[9].id], toManualPlaylist: short, at: .top)
        try await store.addTracks([songs[9].id], toManualPlaylist: empty)
        try check("After songs were added")
        try await store.moveTracks(from: [0], to: 3, inManualPlaylist: short)
        try check("After a move")
        try await store.deleteTracks(ids: [songs[0].id, songs[9].id])
        try check("After songs left the library")
    }

    /// "25 random songs" showed 25 others as soon as one of them got a heart or was heard to the end.
    func testARandomSmartPlaylistKeepsItsSongsAfterAHeart() async throws {
        let store = try await makeStore(Self.songs(400))
        let random = SmartPlaylist(name: "Random", sortBy: .random, limit: SmartPlaylistLimit(amount: 25, unit: .tracks))
        try await store.upsertSmartPlaylist(random)
        let playlist = try XCTUnwrap(store.smartPlaylist(by: random.id))
        let before = store.tracks(for: playlist).map(\.id)
        XCTAssertEqual(before.count, 25)

        await store.setLoved(true, for: [before[3]])
        XCTAssertEqual(store.tracks(for: playlist).map(\.id), before, "After a heart")
        await store.setStarRating(4, for: [before[5]])
        XCTAssertEqual(store.tracks(for: playlist).map(\.id), before, "After a rating")
        await store.reload()
        XCTAssertEqual(store.tracks(for: playlist).map(\.id), before, "After the library was read again")
        XCTAssertEqual(store.sharedSongsAndSeconds(in: playlist).songs.map(\.id), before)
    }

    func testTheLengthOfASmartPlaylistFollowsItsSongs() async throws {
        let store = try await makeStore(Self.songs(400))
        let loved = SmartPlaylist(
            name: "Loved",
            rootGroup: SmartRuleGroup(
                matchMode: .all,
                children: [.predicate(SmartRulePredicate(field: .isLoved, op: .isTrue, value: "true"))]
            )
        )
        try await store.upsertSmartPlaylist(loved)

        func check(_ place: String) async throws {
            // The rules are applied away from the main thread. What is shown until then has to fit together too.
            for _ in 0..<200 {
                let playlist = try XCTUnwrap(store.smartPlaylist(by: loved.id))
                for _ in 0..<2 {
                    let shown = store.songsAndSeconds(in: playlist)
                    XCTAssertEqual(shown.songs, store.tracks(for: playlist), place)
                    XCTAssertEqual(
                        shown.seconds, shown.songs.reduce(0) { $0 + $1.effectiveDurationSeconds }, accuracy: 0.001, place
                    )
                }
                if Set(store.tracks(for: playlist).map(\.id)) == Set(store.allLovedTracks.map(\.id)) { return }
                try await Task.sleep(for: .milliseconds(20))
            }
            XCTFail("\(place): the songs never came")
        }
        try await check("At the start")
        let other = try XCTUnwrap(store.tracks.first { !$0.isLoved }).id
        store.applySurgicalTrackPatches(trackIDs: [other]) { $0.isLoved = true }
        try await check("One song more")
        store.applySurgicalTrackPatches(trackIDs: [other]) { $0.durationSeconds = 5_000 }
        XCTAssertEqual(store.track(by: other)?.effectiveDurationSeconds, 5_000)
        try await check("Another length")
        let playlist = try XCTUnwrap(store.smartPlaylist(by: loved.id))
        XCTAssertEqual(store.songsAndSeconds(in: playlist).songs.first { $0.id == other }?.durationSeconds, 5_000)
        store.applySurgicalTrackPatches(trackIDs: [other]) { $0.isLoved = false }
        try await check("One song less")
    }

    // MARK: - Home

    func testTheTopFoldersTellWhetherThereAreFoldersAtAll() async throws {
        let full = try await makeStore(Self.songs(200))
        XCTAssertFalse(full.folders.isEmpty)
        XCTAssertFalse(full.allFlattenedFolders().isEmpty)
        let empty = try await makeStore([])
        XCTAssertTrue(empty.folders.isEmpty)
        XCTAssertTrue(empty.allFlattenedFolders().isEmpty)
    }
}

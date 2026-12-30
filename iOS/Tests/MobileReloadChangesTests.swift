import SonoKeepCore
import XCTest
@testable import SonoKeep

/// What somebody does while the library is read must be on every page afterwards. With many songs, or while songs arrive
/// over Wi-Fi, that is most of the time.
@MainActor
final class MobileReloadChangesTests: XCTestCase {
    private var database: LibraryDatabase!
    private let songs = (0..<6).map { index in
        Track(filePath: "/Music/Album/\(index).flac", durationSeconds: 200, title: "Song \(index)", artists: ["Artist"],
              album: "Album", genres: [index < 2 ? "Jazz" : "Rock"], trackNumber: index + 1)
    }

    private func makeStore() async throws -> MobileLibraryStore {
        database = try LibraryDatabase(inMemory: true)
        try await database.upsertTracks(songs)
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "audio.sonokeep.tests.\(UUID().uuidString)"))
        return MobileLibraryStore(database: database, inMemory: true, userDefaults: defaults)
    }

    override func tearDown() async throws {
        database?.closeSynchronously()
        database = nil
        try await super.tearDown()
    }

    /// Runs once while the library is read again.
    private func reload(_ store: MobileLibraryStore, meanwhile: @escaping @MainActor () async -> Void) async {
        store.onReloadReadForTesting = {
            store.onReloadReadForTesting = nil
            await meanwhile()
        }
        await store.reload()
    }

    func testASmartPlaylistChangedWhileTheLibraryIsReadShowsItsNewSongs() async throws {
        let store = try await makeStore()
        func rules(_ genre: String) -> SmartRuleGroup {
            SmartRuleGroup(children: [.predicate(SmartRulePredicate(field: .genre, op: .equals, value: genre))])
        }
        let list = SmartPlaylist(name: "Mine", rootGroup: rules("Jazz"))
        try await store.upsertSmartPlaylist(list)
        await reload(store) {
            var changed = list
            changed.rootGroup = rules("Rock")
            try? await store.upsertSmartPlaylist(changed)
        }
        let shown = try XCTUnwrap(store.smartPlaylists.first)
        XCTAssertEqual(store.songCount(in: shown), 4)
        XCTAssertEqual(Set(store.tracks(for: shown).map(\.title)), ["Song 2", "Song 3", "Song 4", "Song 5"])
    }

    /// Now Playing is there before the library after a start.
    func testASongLovedBeforeTheLibraryIsThereIsLovedInTheLibrary() async throws {
        let store = try await makeStore()
        let song = songs[3]
        var told: [Track] = []
        store.onTrackUpdated = { told.append($0) }
        store.onTracksUpdated = { told += $0 }
        await reload(store) {
            await store.setLoved(true, for: [song.id])
            XCTAssertNil(store.track(by: song.id))
        }
        XCTAssertEqual(told.map(\.id), [song.id], "Now Playing shows the heart too")
        XCTAssertEqual(told.last?.isLoved, true)
        XCTAssertEqual(store.track(by: song.id)?.isLoved, true)
        XCTAssertEqual(store.allLovedTracks.map(\.id), [song.id])
        XCTAssertEqual(store.lovedTracks(limit: 10).map(\.id), [song.id])
    }

    func testAPlayCountedWhileTheLibraryIsReadStaysInTheNumbers() async throws {
        let store = try await makeStore()
        await store.reload()
        XCTAssertEqual(store.playHistoryStats.totalPlays, 0)
        let song = songs[0]
        let database = try XCTUnwrap(self.database)
        await reload(store) {
            let now = Date()
            try? await database.recordPlay(trackID: song.id, completed: true, durationPlayed: 200, playedAt: now)
            store.applyTrackMetadataDeltaNotification(Notification(
                name: .sonoKeepMobileTrackMetadataDidChange, object: nil,
                userInfo: [MobileTrackDeltaUserInfoKey.trackID: song.id, MobileTrackDeltaUserInfoKey.playCount: 1,
                           MobileTrackDeltaUserInfoKey.lastPlayed: now]
            ))
            for _ in 0..<200 where store.playHistoryStats.totalPlays == 0 { try? await Task.sleep(for: .milliseconds(10)) }
        }
        XCTAssertEqual(store.playHistoryStats.totalPlays, 1)
        XCTAssertEqual(store.track(by: song.id)?.playCount, 1)
    }

    /// Another reload, for example for a song that arrived, takes the place of the one after the edit.
    func testThePlayerHearsOfNewTagsAlsoWhenTheLibraryIsReadTwice() async throws {
        let store = try await makeStore()
        await store.reload()
        var titles: [String] = []
        store.onTrackUpdated = { titles.append($0.title) }
        store.onTracksUpdated = { titles += $0.map(\.title) }
        store.onReloadReadForTesting = {
            store.onReloadReadForTesting = nil
            Task { await store.reload() }
            for _ in 0..<20 { await Task.yield() }
        }
        var draft = MobileTagEditDraft()
        draft.title = .set("New Title")
        try await store.applyTagEdits(draft, to: [songs[1].id])
        XCTAssertEqual(store.track(by: songs[1].id)?.title, "New Title")
        XCTAssertEqual(titles.last, "New Title")
    }

    /// A sync writes the heart, the stars and the title from the Mac into the library while the song is in the queue.
    func testThePlayerHearsWhatASyncChangedInSongsOfTheQueue() async throws {
        let store = try await makeStore()
        await store.reload()
        var told: [Track] = []
        store.onTrackUpdated = { told.append($0) }
        store.onTracksUpdated = { told += $0 }
        var fromMac = try XCTUnwrap(store.track(by: songs[1].id))
        fromMac.title = "Title from the Mac"
        fromMac.isLoved = true
        fromMac.playCount += 7
        try await database.upsertTracks([fromMac])
        await store.reload()
        for _ in 0..<200 where told.isEmpty { try? await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(told.map(\.id), [fromMac.id], "Only the song that changed")
        XCTAssertEqual(told.first?.title, "Title from the Mac")
        XCTAssertEqual(told.first?.isLoved, true)
        XCTAssertEqual(told.first?.playCount, fromMac.playCount)

        told = []
        await store.reload()
        try? await Task.sleep(for: .milliseconds(200))
        XCTAssertTrue(told.isEmpty, "Nothing changed")
    }

    /// Two albums with one title changed their places on the page of an artist or a genre each time the library was read.
    func testAlbumsWithTheSameTitleKeepTheirOrder() async throws {
        let store = try await makeStore()
        let hits = (0..<12).map { index in
            Track(filePath: "/Music/\(index)/1.flac", durationSeconds: 200, title: "One", artists: ["Band \(index)"],
                  album: "Greatest Hits", genres: ["Pop"])
        }
        try await database.upsertTracks(hits)
        await store.reload()
        let albums = store.albums(inGenre: "Pop").map(\.id)
        XCTAssertEqual(albums.count, 12)
        XCTAssertEqual(albums, albums.sorted())
    }
}

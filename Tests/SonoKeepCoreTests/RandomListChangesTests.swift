import XCTest
@testable import SonoKeepCore

final class RandomListChangesTests: XCTestCase {
    private func threeSongs() -> [Track] {
        ["Alpha", "Beta", "Gamma"].enumerated().map { index, artist in
            var track = Track(filePath: "/disk/\(index).flac", format: .flac, title: "Song \(index)", artists: [artist], album: "Album \(index)")
            track.year = 2000 - index
            return track
        }
    }

    /// The app hands over the new definitions and asks again, nothing else in the library has changed.
    func testAnEditedCustomTagSortsAndFindsAtOnce() async throws {
        let db = try LibraryDatabase.inMemory()
        try await db.upsertTracks(threeSongs())
        let store = VirtualizedTrackStore(database: db, pageSize: 2, maxCachedPages: 8)
        let sort = TrackSortSpec(field: "virtual:mine")
        for (expression, artists, query, number) in [("artist", ["Alpha", "Beta", "Gamma"], "virtual:mine:alpha", 1), ("year", ["Gamma", "Beta", "Alpha"], "virtual:mine:alpha", 0)] {
            let tags = [VirtualTagDefinition(key: "mine", displayName: "Mine", expression: expression)]
            let rows = try await store.fetchPage(offset: 0, limit: 3, sort: sort, virtualTags: tags)
            XCTAssertEqual(rows.map(\.artist), artists, expression)
            XCTAssertEqual(store.cachedRow(at: 0, sort: sort)?.artist, artists[0], expression)
            let count = try await store.count(matching: query, virtualTags: tags)
            XCTAssertEqual(count, number, expression)
        }
        await db.close()
    }

    func testARatingMovesSongsInAListSortedByACustomTagOfRatings() async throws {
        let db = try LibraryDatabase.inMemory()
        var tracks = threeSongs()
        try await db.upsertTracks(tracks)
        let store = VirtualizedTrackStore(database: db, pageSize: 2, maxCachedPages: 8)
        let tags = VirtualTagDefinition.builtIns + [VirtualTagDefinition(key: "mine", displayName: "Mine", expression: "star_rating")]
        let byStars = TrackSortSpec(field: "virtual:mine"), byDecade = TrackSortSpec(field: "virtual:decade")
        for sort in [byStars, byDecade] { _ = try await store.fetchPage(offset: 0, limit: 3, sort: sort, virtualTags: tags) }
        try await db.setTracksRating(trackIDs: [tracks[0].id], rating: 100)
        tracks[0].rating = 100
        store.updateListeningMarks(of: [tracks[0]], saved: true)
        XCTAssertEqual(store.cachedRow(at: 2, sort: byDecade)?.rating, 100, "a list the stars do not move stays on screen")
        let rows = try await store.fetchPage(offset: 0, limit: 3, sort: byStars, virtualTags: tags)
        XCTAssertEqual(rows.map(\.artist), ["Beta", "Gamma", "Alpha"])
        await db.close()
    }

    func testASkipMovesSongsInAListSortedBySkips() async throws {
        let db = try LibraryDatabase.inMemory()
        let tracks = threeSongs()
        try await db.upsertTracks(tracks)
        let store = VirtualizedTrackStore(database: db, pageSize: 2, maxCachedPages: 8)
        let sort = TrackSortSpec(field: "skipCount", ascending: false)
        _ = try await store.fetchPage(offset: 0, limit: 3, sort: sort)
        try await db.recordPlay(trackID: tracks[2].id, completed: false)
        let skipped = try await db.fetchTracks(ids: [tracks[2].id])
        store.updateListeningMarks(of: skipped, saved: true, changedFields: .playCounts)
        let rows = try await store.fetchPage(offset: 0, limit: 3, sort: sort)
        XCTAssertEqual(rows.map(\.artist), ["Gamma", "Alpha", "Beta"])
        await db.close()
    }
}

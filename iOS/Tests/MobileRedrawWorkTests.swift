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
}

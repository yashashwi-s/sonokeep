import Foundation
import XCTest
@testable import SonoKeepCore

/// Target: SonoKeepCoreTests. For number 54, on `claude/neon-library-wip-speed`.
/// An album artist that holds only blanks is no album artist, so the artists tell albums of the same name apart.
final class BlankAlbumArtistCountsTests: XCTestCase {

    private func song(_ artist: String, albumArtists: [String]) -> Track {
        Track(
            filePath: "/Music/\(artist)/\(UUID().uuidString).flac", format: .flac,
            title: "Song", artists: [artist], album: "Greatest Hits", albumArtists: albumArtists
        )
    }

    /// Red now: the second song is taken for the album of the first one.
    func testAlbumsOfTheSameNameStayApartWhenTheAlbumArtistIsBlank() {
        for blank in [[" "], [""], ["\t", "  "]] {
            let songs = ["Queen", "Abba", "Blur"].map { song($0, albumArtists: blank) }
            XCTAssertEqual(Set(songs.map { AlbumGrouper.canonicalAlbumKey(for: $0) }).count, 3)

            let summary = CollectionFormatSummary.build(from: songs)
            XCTAssertEqual(summary.totalAlbums, 3, "Album artist \(blank)")
            XCTAssertEqual(summary.formats.first?.albumCount, 3, "Album artist \(blank)")
        }
    }

    /// A guard, green before and after the repair.
    func testOneAlbumStaysOneAlbum() {
        let blank = [song("Queen", albumArtists: [" "]), song("Queen", albumArtists: [" "])]
        XCTAssertEqual(CollectionFormatSummary.build(from: blank).totalAlbums, 1)
        let named = [song("Queen", albumArtists: ["Various"]), song("Abba", albumArtists: ["Various"])]
        XCTAssertEqual(CollectionFormatSummary.build(from: named).totalAlbums, 1)
    }
}

import XCTest
@testable import SonoKeepCore
@testable import SonoKeepUI

/// Albums and artists without tags are named in the language of the app. What they are found by stays the same.
@MainActor
final class UnknownNamesInOtherLanguagesTests: XCTestCase {
    func testAlbumsWithoutTagsAreNamedInGerman() async throws {
        let song = Track(filePath: "/Records/untagged.flac", format: .flac, title: "Song")
        let group = try XCTUnwrap(AlbumGrouper.group(tracks: [song]).first)
        let card = AlbumSummaryCardModel(
            id: group.id, album: group.title, albumArtist: group.albumArtist,
            year: group.year, trackCount: group.trackCount,
            artworkHash: group.artworkHash, trackIDs: group.trackIDs
        )
        try await OtherLanguage.show("de") {
            XCTAssertEqual(card.displayAlbum, "Unbekanntes Album")
            XCTAssertEqual(card.displayArtist, "Unbekannter Künstler")
            XCTAssertEqual(GroupedNames.shown("Unknown Composer"), "Unbekannter Komponist")
            XCTAssertEqual(GroupedNames.shown("Various Artists"), "Verschiedene Interpreten")
            XCTAssertEqual(GroupedNames.shown("Kind of Blue"), "Kind of Blue")
            XCTAssertEqual(AlbumGrouper.group(tracks: [song]).first?.id, group.id)
        }
        XCTAssertEqual(card.album, group.title)
    }
}

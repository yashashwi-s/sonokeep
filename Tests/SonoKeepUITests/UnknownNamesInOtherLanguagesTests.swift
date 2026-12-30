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
        XCTAssertEqual(card.displayAlbum, GroupedNames.shown("Unknown Album"))
        XCTAssertEqual(card.displayArtist, GroupedNames.shown("Unknown Artist"))
        XCTAssertEqual(GroupedNames.shown("Kind of Blue"), "Kind of Blue")
        XCTAssertEqual(card.album, group.title)
        let words = try Self.catalogue()
        for name in ["Unknown Artist", "Unknown Album", "Unknown Composer", "Various Artists"] {
            let languages = words[name]?["localizations"] as? [String: Any]
            XCTAssertEqual(languages.map { Set($0.keys) }, ["en", "de", "es", "fr", "ja", "ko", "zh-Hans"], name)
        }
    }

    /// The test's own bundle has no words, so the catalogue is asked for them.
    private static func catalogue() throws -> [String: [String: Any]] {
        let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/SonoKeepApp/Resources/Localizable.xcstrings")
        let read = try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any]
        return try XCTUnwrap(read?["strings"] as? [String: [String: Any]])
    }

    /// These names stood in English on the pages of every language, though the catalogue has them.
    func testTheWordsOfTheInsightsPagesAreInTheCatalogue() throws {
        let words = try Self.catalogue()
        func german(_ name: String) -> String? {
            let unit = ((words[name]?["localizations"] as? [String: Any])?["de"] as? [String: Any])?["stringUnit"] as? [String: Any]
            return unit?["value"] as? String
        }
        XCTAssertEqual(german(IntegritySegmentKind.unscanned.displayLabel), "Nicht geprüft")
        XCTAssertEqual(german(IntegritySegmentKind.inconclusive.displayLabel), "Kein eindeutiges Ergebnis")
        XCTAssertEqual(german(ResolutionBucketKind.lossy.displayLabel), "Verlustbehaftet")
        XCTAssertEqual(ResolutionBucketKind.cd16_44.displayLabel, "16/44.1")
        XCTAssertEqual(german(YearInReviewExportModule.heroMetrics.displayName), "Wichtigste Zahlen")
        XCTAssertEqual(german(YearInReviewExportModule.peakHeatmap.displayName), "Haupthörzeiten")
        for kind in ResolutionBucketKind.allCases {
            XCTAssertEqual(ResolutionBucketKind.allCases.filter { $0.displayLabel == kind.displayLabel }, [kind], "A click finds the bar by its name")
        }
    }
}

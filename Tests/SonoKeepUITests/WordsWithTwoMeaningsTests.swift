import XCTest
@testable import SonoKeepCore
@testable import SonoKeepMetadata
@testable import SonoKeepUI

/// One English word for two things has two translations, and texts with a number in them are translated too.
@MainActor
final class WordsWithTwoMeaningsTests: XCTestCase {
    func testInEnglishTheWordsStayAsTheyWere() {
        XCTAssertEqual(Track.lovedWord, "Loved")
        XCTAssertEqual(SpectralVerdict.lossy.badgeLabel(), "LOSSY")
    }

    /// The test's own bundle has no words, so the catalogue is asked for them.
    func testEachMeaningHasItsOwnWord() throws {
        let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/SonoKeepApp/Resources/Localizable.xcstrings")
        let read = try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any]
        let words = try XCTUnwrap(read?["strings"] as? [String: [String: Any]])
        func french(_ key: String) -> String? {
            let languages = words[key]?["localizations"] as? [String: Any]
            return ((languages?["fr"] as? [String: Any])?["stringUnit"] as? [String: Any])?["value"] as? String
        }
        let expected = [
            "song.loved": "Aimé", "Loved": "Aimés",
            "cover.back": "Verso", "Back": "Retour",
            "journal.peakHour": "Heure de pointe", "Peak": "Pic",
            "LOSSY": "AVEC PERTES",
            "Top 0.5 dB: A %@ · B %@": "0,5 dB supérieurs\u{a0}: A %@ · B %@"
        ]
        for (key, word) in expected { XCTAssertEqual(french(key), word, key) }
    }
}

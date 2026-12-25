import XCTest
import SonoKeepTestSupport
@testable import SonoKeepCore
@testable import SonoKeepMetadata
@testable import SonoKeepUI

/// Faults somebody meets who tries every button of the workbench.
@MainActor
final class ToolFaultTests: XCTestCase {
    /// Previewing one suggestion, or leaving one out, changed every spelling of that genre.
    func testAGenreSuggestionChangesOnlyItsOwnSpelling() {
        var capital = Track(filePath: "/Music/genre/1.flac", title: "One")
        capital.genres = ["ROCK"]
        var small = Track(filePath: "/Music/genre/2.flac", title: "Two")
        small.genres = [" rock ", "Pop"]
        var both = Track(filePath: "/Music/genre/3.flac", title: "Three")
        both.genres = ["Jazz", "jazz"]
        let suggestion = GenreSuggestion(sourceGenre: "rock", suggestedTargets: ["Rock"], reason: "", affectedCount: 1)
        let changed = applyingGenreSuggestions([suggestion], to: [capital, small, both])
        XCTAssertEqual(changed[0].genres, ["ROCK"], "Another spelling, which the suggestion does not name")
        XCTAssertEqual(changed[1].genres, ["Rock", "Pop"])
        XCTAssertEqual(changed[2].genres, ["Jazz", "jazz"], "A song the suggestion does not count")
    }
}

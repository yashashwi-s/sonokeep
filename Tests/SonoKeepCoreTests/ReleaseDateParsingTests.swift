import XCTest
@testable import SonoKeepCore

/// The date patterns are compiled once and shared, so every format is checked, in mixed order.
final class ReleaseDateParsingTests: XCTestCase {
    func testEveryReleaseDateFormatStillParses() {
        let expected = OnThisDayCalculator.ParsedReleaseDate(year: 2001, month: 12, day: 6)
        let accepted = [
            "2001-12-06", "2001/12/6", "2001.12.06", "20011206", "2001-12-06T10:00:00Z",
            "6 Dec 2001", "06 December 2001", "Dec 6, 2001", "December 6 2001", "  2001-12-06  "
        ]
        for _ in 0..<2 {
            for text in accepted {
                XCTAssertEqual(OnThisDayCalculator.parseReleaseDate(text), expected, text)
            }
        }
        for text in ["2001", "2001-12", "2001-13-06", "6 Smarch 2001", "", "   "] {
            XCTAssertNil(OnThisDayCalculator.parseReleaseDate(text), text)
        }
        XCTAssertNil(OnThisDayCalculator.parseReleaseDate(nil))
    }
}

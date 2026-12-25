import SonoKeepCore
import XCTest
@testable import SonoKeep

/// Devices that are set up for another language, region or keyboard.
@MainActor
final class MobileOtherRegionTests: XCTestCase {
    // MARK: - Typed numbers

    func testDigitsOfOtherScriptsCountAsNumbers() {
        XCTAssertEqual("٤٥٣٤٠".withPlainDigits, "45340", "Arabic")
        XCTAssertEqual("۱۲۳".withPlainDigits, "123", "Persian")
        XCTAssertEqual("१२".withPlainDigits, "12", "Hindi")
        XCTAssertEqual("１９９９".withPlainDigits, "1999", "Full width, from a Japanese keyboard")
        XCTAssertEqual("123".withPlainDigits, "123")
        XCTAssertEqual("五 ½ 9 名前".withPlainDigits, "五 ½ 9 名前", "Only digits change")
    }

    func testASmartRuleTakesADecimalComma() {
        func canSave(_ value: String) -> Bool {
            let rule = SmartRulePredicate(field: .bpm, op: .greaterThan, value: value)
            return SmartRuleRows.canSave(SmartRuleGroup(children: [.predicate(rule)]))
        }
        let german = Locale(identifier: "de_DE")
        XCTAssertFalse(canSave("120,5"))
        XCTAssertEqual("120,5".asStoredNumber(locale: german), "120.5")
        XCTAssertTrue(canSave("120,5".asStoredNumber(locale: german)))
        XCTAssertTrue(canSave("١٢٠٫٥".asStoredNumber(locale: german)))
        XCTAssertEqual("1,200".asStoredNumber(locale: Locale(identifier: "en_US")), "1,200", "There the comma is not a decimal one")
    }
}

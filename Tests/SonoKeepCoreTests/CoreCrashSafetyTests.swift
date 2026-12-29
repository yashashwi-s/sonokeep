import XCTest
@testable import SonoKeepCore

final class CoreCrashSafetyTests: XCTestCase {
    private let virtualTagEngine = VirtualTagEngine()

    func testVirtualTagRegexOutOfRangeAndNonFiniteGroupIndex() throws {
        let track = Track(filePath: "/music/test.flac", title: "Hello World")

        XCTAssertEqual(try virtualTagEngine.evaluate(expression: #"regex("abc", "(a)", "1e30")"#, for: track), "")
        XCTAssertEqual(try virtualTagEngine.evaluate(expression: #"regex("abc", "(a)", "-1e30")"#, for: track), "")
        XCTAssertEqual(try virtualTagEngine.evaluate(expression: #"regex("abc", "(a)", 1000000000000000000000000000000)"#, for: track), "")
        XCTAssertEqual(try virtualTagEngine.evaluate(expression: #"regex("abc", "(a)", "nan")"#, for: track), "a")
        XCTAssertEqual(try virtualTagEngine.evaluate(expression: #"regex("abc", "(a)", "inf")"#, for: track), "")
        XCTAssertEqual(try virtualTagEngine.evaluate(expression: #"regex("abc", "(a)", "-inf")"#, for: track), "")
        XCTAssertEqual(try virtualTagEngine.evaluate(expression: #"regex("abc", "(a)", 1)"#, for: track), "a")
    }

    func testVirtualTagSplitOutOfRangeAndNonFiniteIndex() throws {
        let track = Track(filePath: "/music/test.flac", title: "Hello World")

        XCTAssertEqual(try virtualTagEngine.evaluate(expression: #"split("a,b,c", ",", "1e30")"#, for: track), "")
        XCTAssertEqual(try virtualTagEngine.evaluate(expression: #"split("a,b,c", ",", "-1e30")"#, for: track), "")
        XCTAssertEqual(try virtualTagEngine.evaluate(expression: #"split("a,b,c", ",", 1000000000000000000000000000000)"#, for: track), "")
        XCTAssertEqual(try virtualTagEngine.evaluate(expression: #"split("a,b,c", ",", "nan")"#, for: track), "a")
        XCTAssertEqual(try virtualTagEngine.evaluate(expression: #"split("a,b,c", ",", "inf")"#, for: track), "")
        XCTAssertEqual(try virtualTagEngine.evaluate(expression: #"split("a,b,c", ",", "-inf")"#, for: track), "")
        XCTAssertEqual(try virtualTagEngine.evaluate(expression: #"split("a,b,c", ",", 1)"#, for: track), "b")
        XCTAssertEqual(try virtualTagEngine.evaluate(expression: #"split("a,b,c", ",", -1)"#, for: track), "c")
    }

    func testVirtualTagSubstrBoundsAndLengthOverflow() throws {
        let track = Track(filePath: "/music/test.flac", title: "Hello World")

        XCTAssertEqual(try virtualTagEngine.evaluate(expression: #"substr("abc", "1e30")"#, for: track), "")
        XCTAssertEqual(try virtualTagEngine.evaluate(expression: #"substr("abc", 1000000000000000000000000000000)"#, for: track), "")
        XCTAssertEqual(try virtualTagEngine.evaluate(expression: #"substr("abc", "nan")"#, for: track), "abc")
        XCTAssertEqual(try virtualTagEngine.evaluate(expression: #"substr("abc", "inf")"#, for: track), "")
        XCTAssertEqual(try virtualTagEngine.evaluate(expression: #"substr("abc", "-inf")"#, for: track), "abc")
        XCTAssertEqual(try virtualTagEngine.evaluate(expression: #"substr("abc", 1, 9223372036854774784)"#, for: track), "bc")
        XCTAssertEqual(try virtualTagEngine.evaluate(expression: #"substr("abc", 1, "1e30")"#, for: track), "bc")
        XCTAssertEqual(try virtualTagEngine.evaluate(expression: #"substr("abc", 1, "nan")"#, for: track), "")
        XCTAssertEqual(try virtualTagEngine.evaluate(expression: #"substr("abc", 1, "inf")"#, for: track), "bc")
        XCTAssertEqual(try virtualTagEngine.evaluate(expression: #"substr("abc", -5, 2)"#, for: track), "ab")

        // Verify start + length overflow is prevented even when start >= 1024 and length == 9223372036854774784.
        let longText = String(repeating: "x", count: 1024) + "yz"
        let longExpr = "substr(\"\(longText)\", 1024, 9223372036854774784)"
        XCTAssertEqual(try virtualTagEngine.evaluate(expression: longExpr, for: track), "yz")
    }

    func testVirtualTagDeepNestingReturnsErrorWithoutStackOverflow() throws {
        let track = Track(filePath: "/music/test.flac", title: "Hello World")
        let deepParens = String(repeating: "(", count: 500) + "1" + String(repeating: ")", count: 500)

        XCTAssertThrowsError(try virtualTagEngine.evaluate(expression: deepParens, for: track))
        if case .success = virtualTagEngine.validate(expression: deepParens) {
            XCTFail("Expected deeply nested parentheses to fail validation")
        }

        let def = VirtualTagDefinition(key: "deep", displayName: "Deep", expression: deepParens)
        XCTAssertEqual(virtualTagEngine.evaluate(definition: def, for: track), "")

        let deepUnary = String(repeating: "!", count: 500) + "true"
        XCTAssertThrowsError(try virtualTagEngine.evaluate(expression: deepUnary, for: track))

        // Flat binary chains remain valid and must not hit nesting-depth limits.
        let longFlatChain = Array(repeating: "1", count: 150).joined(separator: " + ")
        XCTAssertEqual(try virtualTagEngine.evaluate(expression: longFlatChain, for: track), "150")
    }
}

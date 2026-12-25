import XCTest
@testable import SonoKeepCore

/// Target: SonoKeepCoreTests. For 1c0fa1bb on `claude/neon-safety-wip-crash-core`.
/// A flat formula (`a || b || c ...`) is not nested: the parser reads it in a loop. It is refused all the same from 102 terms on.
final class LongVirtualTagChainStillWorksTests: XCTestCase {
    private static func chain(_ n: Int) -> String {
        "if(" + (1...n).map { "genre == \"Genre \($0)\"" }.joined(separator: " || ") + ", \"Mine\", \"Other\")"
    }
    private static func check(_ n: Int) {
        let engine = VirtualTagEngine()
        let tag = VirtualTagDefinition(key: "k", displayName: "K", expression: chain(n))
        for (genre, want) in [("Genre 1", "Mine"), ("Genre \(n)", "Mine"), ("Polka", "Other")] {
            XCTAssertEqual(engine.evaluate(definition: tag, for: Track(filePath: "/a.flac", title: "A", genres: [genre])), want, "\(n) terms")
        }
        if case .failure(let e) = engine.validate(expression: tag.expression) { XCTFail("\(n) terms refused: \(e)") }
    }
    func testAListOfNinetyGenres() { Self.check(90) }
    func testAListOfOneHundredAndTwentyGenres() { Self.check(120) }
    func testAListOfOneHundredAndTwentyGenresAwayFromTheMainThread() async {
        await Task.detached { LongVirtualTagChainStillWorksTests.check(120) }.value
    }
}

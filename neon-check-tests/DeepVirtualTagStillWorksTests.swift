import Foundation
import XCTest
@testable import SonoKeepCore

/// Target: SonoKeepCoreTests. For number 69, on `claude/neon-library-wip-tags`.
/// A long lookup table is written as one `if` inside the other. Version 1.0.1 set no limit; now everything deeper than 64
/// gives an empty tag. The formula here has 70 levels.
final class DeepVirtualTagStillWorksTests: XCTestCase {
    private static let count = 70
    private static let tag = VirtualTagDefinition(
        key: "shelf", displayName: "Shelf",
        expression: (1...count).map { "if(genre == \"Genre \($0)\", \"Shelf \($0)\", " }.joined()
            + "\"Other\"" + String(repeating: ")", count: count)
    )

    private static func shelves() -> [String] {
        let engine = VirtualTagEngine()
        return ["Genre 1", "Genre \(count)", "Polka"].map {
            engine.evaluate(definition: tag, for: Track(filePath: "/Music/a.flac", title: "A", genres: [$0]))
        }
    }

    /// Red now: all three are empty.
    func testALongLookupTableStillGivesItsValues() {
        XCTAssertEqual(Self.shelves(), ["Shelf 1", "Shelf \(Self.count)", "Other"])
        if case .failure(let error) = VirtualTagEngine().validate(expression: Self.tag.expression) {
            XCTFail("The editor refuses a formula it took before: \(error)")
        }
    }

    /// Red now. Away from the main thread the stack is small. If this one crashes after the repair instead of failing,
    /// the parser needs less stack for each level, or the work a thread with a larger one.
    func testItAlsoWorksAwayFromTheMainThread() async {
        let shelves = await Task.detached { DeepVirtualTagStillWorksTests.shelves() }.value
        XCTAssertEqual(shelves, ["Shelf 1", "Shelf \(Self.count)", "Other"])
    }
}

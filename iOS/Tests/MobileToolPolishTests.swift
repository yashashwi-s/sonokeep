import SonoKeepCore
import XCTest
@testable import SonoKeep

/// Names and words of the tool pages that people open once out of curiosity.
final class MobileToolPolishTests: XCTestCase {
    func testEveryInstrumentHasANameOfItsOwn() {
        XCTAssertNotEqual(MusicSurface.bench.mobileTitle, wm("bench.hold"), "The page had the name of its button")
        XCTAssertEqual(Set(MusicSurface.allCases.map(\.mobileTitle)).count, MusicSurface.allCases.count)
        for surface in MusicSurface.allCases {
            XCTAssertFalse(surface.mobileTitle.hasPrefix("waveM."), "Without a translation: \(surface)")
        }
    }
}

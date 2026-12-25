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

    @MainActor
    func testTheSoundMapSaysWhatAppendAndSaveDid() throws {
        let added = try XCTUnwrap(MobileSoundMap.answer(to: .append, songs: 3))
        XCTAssertTrue(added.contains("3"), added)
        let saved = try XCTUnwrap(MobileSoundMap.answer(to: .savePlaylist(name: " Evening "), songs: 3))
        XCTAssertTrue(saved.contains("Evening"), saved)
        XCTAssertFalse(saved.contains(" Evening "), "The playlist is saved without the spaces")
        XCTAssertNil(MobileSoundMap.answer(to: .play, songs: 3), "The music is the answer")
    }
}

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

    @MainActor
    func testMeasuringForTheAtlasEndsWithAResult() throws {
        let all = try XCTUnwrap(MobileMasteringAtlasView.resultText(measured: 12, failed: 0))
        XCTAssertTrue(all.contains("12"), all)
        let some = try XCTUnwrap(MobileMasteringAtlasView.resultText(measured: 12, failed: 3))
        XCTAssertTrue(some.contains("12") && some.contains("3"), some)
        XCTAssertNil(MobileMasteringAtlasView.resultText(measured: 0, failed: 0), "Songs in iCloud have a sentence of their own")
    }

    /// The title of the tag editor is worked out again at every letter typed. With 50,000 songs selected that took an
    /// eighth of a second each time, so it now stops at the first song of another album.
    @MainActor
    func testTheTagEditorKnowsOneAlbumFromSeveral() {
        func song(_ album: String, cover: String? = nil) -> Track {
            Track(filePath: "/tmp/\(UUID().uuidString).flac", format: .flac, title: "Song", album: album, artworkHash: cover)
        }
        XCTAssertTrue(MobileTagEditorSheet.areOneAlbum([song("Blue"), song(" Blue "), song("")]))
        XCTAssertFalse(MobileTagEditorSheet.areOneAlbum([song("Blue"), song("Green")]))
        XCTAssertFalse(MobileTagEditorSheet.areOneAlbum([song(""), song(" ")]))
        XCTAssertFalse(MobileTagEditorSheet.haveDifferentCovers([song("Blue", cover: "a"), song("Blue"), song("Blue", cover: "a")]))
        XCTAssertTrue(MobileTagEditorSheet.haveDifferentCovers([song("Blue"), song("Blue", cover: "a"), song("Blue", cover: "b")]))
        XCTAssertFalse(MobileTagEditorSheet.haveDifferentCovers([song("Blue")]))
    }
}

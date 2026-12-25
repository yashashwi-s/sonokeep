import XCTest
@testable import SonoKeepCore

final class RandomSmartPlaylistTests: XCTestCase {
    private func found(_ text: String, in track: Track, sourceName: String? = nil) -> [Bool] {
        let search = SearchQueryParser.parse(text)
        let names = track.sourceID.flatMap { id in sourceName.map { [id: $0] } } ?? [:]
        let playlist = search.toSmartPlaylist(name: "Saved")
        return [search.matches(track: track, sourceName: sourceName), !SmartPlaylistEvaluator().evaluate(playlist, tracks: [track], sourceNames: names).isEmpty]
    }

    func testASongWithoutATitleIsFoundByItsFileName() {
        let track = Track(filePath: "/disk/Rock/Night train.flac", title: "")
        XCTAssertEqual(found("title:night", in: track), [true, true])
        XCTAssertEqual(found("-title:night", in: track), [false, false])
        let untitled = SmartRulePredicate(field: .title, op: .isEmpty)
        XCTAssertTrue(SmartPlaylistEvaluator().matches(predicate: untitled, track: track), "It still has no title")
    }

    func testAPatternLooksAtOneFieldAtATime() {
        let track = Track(filePath: "/disk/1.flac", title: "Blue", artists: ["Anna", "Night Choir"], album: "Night")
        XCTAssertEqual(found("/blue.*night/", in: track), [false, false])
        XCTAssertEqual(found("-/blue.*night/", in: track), [true, true])
        XCTAssertEqual(found("/anna.*night/", in: track), [true, true], "The artists are shown together")
    }

    func testASearchForAFolderLooksAtItsNameOnly() {
        var track = Track(filePath: "/disk/1.flac", title: "Blue")
        track.sourceID = UUID(uuidString: "0CAFE000-0000-4000-8000-000000000000")
        XCTAssertEqual(found("source:cafe", in: track, sourceName: "Main NAS"), [false, false])
        XCTAssertEqual(found("source:main", in: track, sourceName: "Main NAS"), [true, true])
        XCTAssertTrue(SearchQueryParser.parse("source:0cafe000-0000-4000-8000-000000000000").matches(track: track, sourceName: "Main NAS"))
    }

    func testNumbersInCustomFieldsMeanTheSameInASavedSearch() {
        var track = Track(filePath: "/disk/1.flac", title: "Blue")
        for (text, isFound) in [("custom:mix:>7", false), ("-custom:mix:>7", true), ("custom:mix:!=7", false), ("-custom:mix:!=7", true), ("-custom:mix:5-9", true)] {
            XCTAssertEqual(found(text, in: track), [isFound, isFound], "\(text) without the field")
        }
        track.customFields = ["Mix": ["17"]]
        for (text, isFound) in [("custom:mix:>7", true), ("-custom:mix:>7", false), ("custom:mix:!=7", true), ("-custom:mix:!=17", true), ("custom:mix:7", true)] {
            XCTAssertEqual(found(text, in: track), [isFound, isFound], "\(text) with 17")
        }
    }
}

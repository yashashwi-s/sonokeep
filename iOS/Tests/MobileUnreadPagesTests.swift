import SonoKeepCore
import XCTest
@testable import SonoKeep

/// The work behind the queue page and the record rack.
final class MobileUnreadPagesTests: XCTestCase {
    private func song(_ title: String, artist: String = "Tess Arden", key: String? = nil, bpm: Int? = nil) -> Track {
        Track(filePath: "/Music/\(title).flac", format: .flac, title: title, artists: [artist], album: "Low Tide",
              bpm: bpm, musicalKey: key)
    }

    // MARK: - Queue

    func testTheQueueSearchFindsOnlySongsStillToCome() {
        let songs = [song("Harbour"), song("Now"), song("Harbour Lights"), song("Rain"), song("Lake", artist: "Harbour Choir")]
        XCTAssertEqual(QueueListWork.upcoming(in: songs, after: 1, matching: ""), [2, 3, 4])
        XCTAssertEqual(QueueListWork.upcoming(in: songs, after: 1, matching: "harbour"), [2, 4])
        XCTAssertEqual(QueueListWork.upcoming(in: songs, after: 4, matching: ""), [])
        XCTAssertEqual(QueueListWork.upcoming(in: [], after: 0, matching: "a"), [])
    }

    func testMarksStandOnlyBetweenSongsWithKnownKeyOrTempo() throws {
        let songs = [song("One", key: "8A", bpm: 120), song("Two", key: "8A", bpm: 121), song("Three"), song("Four", bpm: 90)]
        let marks = QueueListWork.transitions(in: songs, analyses: [:], energies: [:])
        XCTAssertEqual(Set(marks.keys), [1])
        let mark = try XCTUnwrap(marks[1])
        XCTAssertEqual(mark.fromTrackID, songs[0].id)
        XCTAssertEqual(mark.toTrackID, songs[1].id)
    }

    // MARK: - Record rack

    func testTheRackKeepsItsPlaceWhenAlbumsArriveOrLeave() {
        XCTAssertEqual(RackPlace.kept("c", old: ["a", "b", "c", "d"], new: ["a", "aa", "b", "c", "d"]), "c")
        XCTAssertEqual(RackPlace.kept("c", old: ["a", "b", "c", "d"], new: ["a", "c", "d"]), "c")
    }

    func testTheRackBeginsAtTheTopAfterANewSortingOrWhenTheAlbumIsGone() {
        XCTAssertNil(RackPlace.kept("c", old: ["a", "b", "c"], new: ["c", "b", "a"]))
        XCTAssertNil(RackPlace.kept("c", old: ["a", "b", "c"], new: ["a", "b"]))
        XCTAssertNil(RackPlace.kept(nil, old: ["a"], new: ["a"]))
    }
}

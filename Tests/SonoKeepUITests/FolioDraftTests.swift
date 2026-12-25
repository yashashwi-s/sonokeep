import XCTest
@testable import SonoKeepCore
@testable import SonoKeepUI

/// Notes written while the music goes on to the next song.
@MainActor
final class FolioDraftTests: XCTestCase {
    /// The note was pinned to the song that had just begun, at its first seconds.
    func testANoteStaysWithTheSongItWasBegunOn() {
        let songs = MacRobot.songs(2)
        var draft = FolioDraft()
        XCTAssertEqual(draft.typed("T", on: songs[0], pins: [], seconds: 191), 191)
        XCTAssertNil(draft.typed("The bridge", on: songs[1], pins: [], seconds: 2), "The place where the note was begun stays")
        XCTAssertEqual(draft.track?.id, songs[0].id)
        XCTAssertNil(draft.typed("", on: songs[1], pins: [], seconds: 3))
        XCTAssertNil(draft.track, "Saved or emptied: the song that plays counts again")
        XCTAssertEqual(draft.typed("N", on: songs[1], pins: [], seconds: 4), 4)
        XCTAssertEqual(draft.track?.id, songs[1].id)
    }
}

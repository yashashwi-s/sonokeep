import XCTest
import SonoKeepCore
@testable import SonoKeepUI

/// Files keep the year inside the release date. The library row has to say the same as the file after an edit.
final class YearEditTests: XCTestCase {

    private func rows(edited: Track, previous: Track) -> TagEditRows.Result {
        TagEditRows(
            updatedTracks: [edited], previousTracksByID: [previous.id: previous],
            snapshots: [TagSnapshot(transactionID: UUID(), trackID: previous.id, filePath: previous.filePath, operationName: "Edit Year", previousTrack: previous)],
            artworkEdits: [:], fileTagsBeforeWrite: [:], fileStampsAfterWrite: [:]
        ).result(rowsNow: nil)
    }

    func testTheReleaseDateFollowsAnEditedYearAndComesBackWithUndo() throws {
        var previous = Track(filePath: "/Music/song.flac", title: "Song")
        previous.year = 1999
        previous.releaseDate = "1999-05-01"
        var edited = previous
        edited.year = 2001

        let saved = try XCTUnwrap(rows(edited: edited, previous: previous).tracks.first)
        XCTAssertEqual(saved.year, 2001)
        XCTAssertEqual(saved.releaseDate, "2001-05-01")
        XCTAssertTrue(saved.userEditedFields.isSuperset(of: ["year", "releaseDate"]))

        let undone = AppState.revertingTagEdit(from: previous, to: saved, in: saved)
        XCTAssertEqual(undone.year, 1999)
        XCTAssertEqual(undone.releaseDate, "1999-05-01")
        XCTAssertTrue(undone.userEditedFields.isEmpty)
    }

    func testAnEditedReleaseDateStaysAsItWasTyped() throws {
        var previous = Track(filePath: "/Music/song.flac", title: "Song")
        previous.year = 1999
        previous.releaseDate = "1999-05-01"
        var edited = previous
        edited.releaseDate = "1980-02-02"
        XCTAssertEqual(rows(edited: edited, previous: previous).tracks.first?.releaseDate, "1980-02-02")
    }
}

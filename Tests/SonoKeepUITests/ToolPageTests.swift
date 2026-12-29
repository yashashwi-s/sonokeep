import XCTest
@testable import SonoKeepCore
@testable import SonoKeepUI

/// What the tool pages remember and show.
@MainActor
final class ToolPageTests: XCTestCase {
    private func songs(_ count: Int) -> [Track] {
        (0..<count).map { Track(filePath: "/Music/\($0).flac", format: .flac, title: "Song \($0)") }
    }

    func testTheSongMenuOfAutoTagStaysShort() {
        let few = songs(30)
        XCTAssertEqual(Array(AutoTagWizardView.nearby(few, around: few[4].id)), few)

        let many = songs(1_000)
        for chosen in [0, 50, 500, 999] {
            let shown = AutoTagWizardView.nearby(many, around: many[chosen].id)
            XCTAssertEqual(shown.count, 201)
            XCTAssertTrue(shown.contains { $0.id == many[chosen].id }, "The chosen song has to be in the menu")
        }
        XCTAssertEqual(AutoTagWizardView.nearby(many, around: nil).first?.id, many[0].id)
    }

    func testRawTagsStayWithASongThatIsBeingEditedWhenThePlayerGoesOn() {
        let two = songs(2)
        XCTAssertEqual(TagWorkbenchView.rawTagSong(playing: two[1], edited: two[0])?.id, two[0].id)
        XCTAssertEqual(TagWorkbenchView.rawTagSong(playing: two[1], edited: nil)?.id, two[1].id)
    }
}

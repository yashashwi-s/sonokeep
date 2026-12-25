import XCTest
@testable import SonoKeep

/// An iPad with several windows: two library windows, or one beside the separate player window.
@MainActor
final class MobileTwoWindowsTests: XCTestCase {
    /// "Couldn't Resume Queue" and "Import Failed" came up in every library window, and never in the player window.
    func testAMessageIsShownByOneWindowOnly() {
        let router = MobileIntentRouter()
        XCTAssertFalse(router.hasWindowMessage)
        XCTAssertNil(router.takeWindowMessage())

        router.queueResumeError = "The queue is gone."
        router.openedFileError = "WMA is not supported."
        XCTAssertTrue(router.hasWindowMessage)
        XCTAssertEqual(router.takeWindowMessage(), MobileWindowMessage(kind: .queue, text: "The queue is gone."))
        XCTAssertTrue(router.hasWindowMessage, "The second message waits for its turn")
        XCTAssertEqual(router.takeWindowMessage(), MobileWindowMessage(kind: .openedFile, text: "WMA is not supported."))
        XCTAssertFalse(router.hasWindowMessage)
        XCTAssertNil(router.takeWindowMessage(), "Nothing is left for the other window")
    }

    /// Without a window on screen no alert can show, so the message has to stay with the router.
    func testAWindowThatIsNotOnScreenTakesNoMessage() {
        let place = WindowPlace()
        XCTAssertTrue(place.isCovered)
        XCTAssertFalse(place.isClosed, "It has not opened yet")
    }
}

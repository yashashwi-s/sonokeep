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

    /// A widget's link brought one window to the front and opened its page in the other one.
    func testALinkOpensInTheWindowItArrivedIn() {
        let router = MobileIntentRouter.shared
        let appHandler = router.onOpenDestination
        let registry = MobileDeepLinkSceneRegistry()
        let left = UUID(), right = UUID()
        defer {
            registry.unregister(id: left)
            registry.unregister(id: right)
            router.onOpenDestination = appHandler
        }
        registry.register(id: left, isActive: false) { _ in }
        registry.register(id: right, isActive: true) { _ in }
        XCTAssertTrue(registry.shouldHandleCrossWindowNotification(for: right), "The one in front")

        registry.deliver(toWindow: left) {
            XCTAssertTrue(registry.shouldHandleCrossWindowNotification(for: left))
            XCTAssertFalse(registry.shouldHandleCrossWindowNotification(for: right), "Not done twice")
        }
        XCTAssertTrue(registry.shouldHandleCrossWindowNotification(for: right), "Only for that link")

        registry.unregister(id: left)
        registry.deliver(toWindow: left) {
            XCTAssertTrue(registry.shouldHandleCrossWindowNotification(for: right), "Its window is closed")
        }
    }

    /// With only the player window open, "Loved" in the widget did nothing.
    func testThePlayerWindowKnowsWhichLinksNeedTheLibrary() throws {
        func needsLibrary(_ address: String) throws -> Bool {
            MobileWindowLink.needsLibraryWindow(try XCTUnwrap(URL(string: address)))
        }
        for page in ["home", "library", "loved", "recently-added", "search"] {
            XCTAssertTrue(try needsLibrary("sonokeep://\(page)"), page)
        }
        XCTAssertFalse(try needsLibrary("sonokeep://now-playing"))
        XCTAssertFalse(try needsLibrary("sonokeep://playback/toggle"))
        XCTAssertFalse(MobileWindowLink.needsLibraryWindow(URL(fileURLWithPath: "/loved/song.mp3")))
    }

    /// An album was open from Albums. "Library" in the widget showed the app, and the album stayed.
    func testALinkToThePartThatIsOpenGoesBackToItsFirstPage() {
        XCTAssertTrue(MobileDeepLinkDestination.library.staysOnPage(.library(.albums)))
        XCTAssertTrue(MobileDeepLinkDestination.recentlyAdded.staysOnPage(.library(.albums)))
        XCTAssertTrue(MobileDeepLinkDestination.loved.staysOnPage(.library(.songs)))
        XCTAssertTrue(MobileDeepLinkDestination.home.staysOnPage(.home))
        XCTAssertFalse(MobileDeepLinkDestination.library.staysOnPage(.library(.songs)))
        XCTAssertFalse(MobileDeepLinkDestination.nowPlaying.staysOnPage(.home), "The player only lies on top")
    }
}

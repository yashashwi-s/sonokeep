import SonoKeepCore
import SonoKeepSync
import SwiftUI
import XCTest
@testable import SonoKeep

/// What happens to something the user started when its page is left, or something else changes, before it ends.
@MainActor
final class MobileRound9ActionsTests: XCTestCase {
    private struct Refused: LocalizedError {
        var errorDescription: String? { "The disk is full." }
    }

    @MainActor
    private final class Gate {
        var goOn: CheckedContinuation<Void, Never>?
    }

    // MARK: - A page that was left

    /// Back was tapped while a playlist was being deleted. The phone buzzed, and nothing said why.
    func testAChangeThatFailsAfterItsPageWasLeftIsSaidByTheWindow() async throws {
        let router = MobileIntentRouter()
        let change = LibraryChange(router: router)
        change.pageAppeared()
        let gate = Gate()
        change.perform("Couldn't delete this playlist") {
            await withCheckedContinuation { gate.goOn = $0 }
            throw Refused()
        }
        while gate.goOn == nil { await Task.yield() }
        change.pageDisappeared()
        gate.goOn?.resume()
        while change.isWorking { await Task.yield() }

        XCTAssertNil(change.failure, "The page can't show it any more")
        let message = try XCTUnwrap(router.takeWindowMessage())
        XCTAssertEqual(message.kind, .page("Couldn't delete this playlist"))
        XCTAssertFalse(message.text.isEmpty)
        XCTAssertFalse(router.hasWindowMessage)
    }

    /// A download from a server, a playlist from Sonic Discover and a copy on the shelf use this.
    func testAProblemIsSaidByTheWindowWhenItsPageWasLeft() throws {
        let router = MobileIntentRouter()
        let presence = PagePresence()
        var onPage: [String] = []
        presence.appeared()
        presence.say("No connection.", title: "Song", router: router) { onPage.append($0) }
        XCTAssertEqual(onPage, ["No connection."])
        XCTAssertFalse(router.hasWindowMessage)

        presence.disappeared()
        presence.say("The disk is full.", title: "Song", router: router) { onPage.append($0) }
        XCTAssertEqual(onPage, ["No connection."], "The page can't show it any more")
        let message = try XCTUnwrap(router.takeWindowMessage())
        XCTAssertEqual(message.kind, .page("Song"))
        XCTAssertEqual(message.text, "The disk is full.")
    }

    func testAChangeThatFailsOnItsPageIsSaidThere() async {
        let router = MobileIntentRouter()
        let change = LibraryChange(router: router)
        change.pageAppeared()
        change.perform("Couldn't delete this playlist") { throw Refused() }
        while change.isWorking { await Task.yield() }
        XCTAssertEqual(change.failure?.title, "Couldn't delete this playlist")
        XCTAssertFalse(router.hasWindowMessage)
    }

    /// The page of an album closes by itself with its last song. "Some storage is still in use" went with it.
    func testAProblemThatGoesWithItsPageIsSaidByTheWindow() async throws {
        let router = MobileIntentRouter()
        let change = LibraryChange(router: router)
        change.pageAppeared()
        change.perform("Couldn't remove these songs") { throw MusicCleanupError(count: 1) }
        while change.isWorking { await Task.yield() }
        XCTAssertNotNil(change.failure)
        change.pageDisappeared()
        XCTAssertNil(change.failure)
        XCTAssertNotNil(router.takeWindowMessage())
    }

    // MARK: - The Mac

    /// Disconnect was tapped while the Mac was asked for its queue. "Requesting queue from Mac…" stayed for good.
    func testDisconnectEndsTheWordsAboutARunningHandoff() {
        let console = StudioLinkSessionController()
        console.setHandingOffForTesting(true, status: "Requesting queue from Mac…")
        console.disconnect()
        XCTAssertNil(console.handoffStatus)

        // What a finished one said may stay.
        console.setHandingOffForTesting(false, status: "Sent 3 songs to Mac.")
        console.disconnect()
        XCTAssertEqual(console.handoffStatus, "Sent 3 songs to Mac.")
    }

    func testAPageThatSwapsItsContentIsNotLeft() {
        let presence = PagePresence()
        XCTAssertFalse(presence.isLeft, "It has not appeared yet")
        presence.appeared()
        presence.appeared()
        presence.disappeared()
        XCTAssertFalse(presence.isLeft)
        presence.disappeared()
        XCTAssertTrue(presence.isLeft)
        presence.appeared()
        XCTAssertFalse(presence.isLeft, "Somebody came back to it")
    }
}

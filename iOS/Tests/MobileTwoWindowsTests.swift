import SonoKeepCore
import SonoKeepSync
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

    /// Mac Remote was open in two windows. Closing one stopped the song, the time and the list of Macs in the other.
    func testTheRemoteGoesOnInOneWindowWhenTheOtherIsPutAway() {
        let client = MobileRemoteControlClient()
        defer { client.stopDiscovery() }
        let left = UUID(), right = UUID()
        client.beginViewing(viewerID: left)
        client.beginViewing(viewerID: right)
        client.beginViewing(viewerID: right)
        XCTAssertTrue(client.isLookingForMacs)

        client.endViewing(viewerID: right, windowIsPutAway: true)
        XCTAssertTrue(client.isLookingForMacs, "The left window still shows the page")
        XCTAssertFalse(client.isPollingSuspended)

        client.endViewing(viewerID: left, windowIsPutAway: false)
        XCTAssertFalse(client.isLookingForMacs)
        XCTAssertFalse(client.isPollingSuspended, "A page that was only left keeps its connection")

        client.beginViewing(viewerID: left)
        client.endViewing(viewerID: left, windowIsPutAway: true)
        XCTAssertFalse(client.isLookingForMacs)
        XCTAssertTrue(client.isPollingSuspended)

        client.beginViewing(viewerID: left)
        XCTAssertTrue(client.isLookingForMacs)
        XCTAssertFalse(client.isPollingSuspended, "It goes on when the window comes back")
    }

    /// The same page of Mac Sync in two windows: leaving it in one ended the search in the other.
    func testTheSearchForMacsGoesOnWhileOneWindowShowsThePage() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let database = try LibraryDatabase.inMemory()
        defer { database.closeSynchronously() }
        let manager = MobileSyncManager(
            database: database, pskStore: InMemorySyncPSKStore(),
            backgroundTasks: MobileSyncBackgroundTasks(
                checkpointStore: MobileSyncCheckpointStore(checkpointURL: folder.appendingPathComponent("checkpoint.json"))
            ),
            stateDirectoryURL: folder, localPeerID: "ipad-windows", notificationCenter: NotificationCenter(),
            observeAppLifecycle: false
        )
        manager.autoSyncEnabled = false
        defer { manager.stopDiscovery() }
        let left = UUID(), right = UUID()
        manager.beginDiscovery(for: left)
        manager.beginDiscovery(for: right)
        XCTAssertEqual(manager.phase, .searching)

        manager.endDiscovery(for: right)
        XCTAssertEqual(manager.phase, .searching, "The left window still looks for a Mac")
        manager.endDiscovery(for: left)
        XCTAssertEqual(manager.phase, .idle)
    }
}

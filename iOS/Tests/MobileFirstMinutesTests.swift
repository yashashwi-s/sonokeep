import Foundation
import SonoKeepCore
import XCTest
@testable import SonoKeep

/// What the pages of Settings say has to be what the app does.
@MainActor
final class MobileFirstMinutesTests: XCTestCase {
    func testSettingsNameTheTransitionThatIsHeard() {
        let sweet = String(localized: "Sweet Fades")
        XCTAssertNil(MobileSettingsView.transitionSummary(sweetFades: false, crossfade: false, seconds: 3))
        XCTAssertEqual(MobileSettingsView.transitionSummary(sweetFades: true, crossfade: false, seconds: 3), sweet)
        XCTAssertEqual(MobileSettingsView.transitionSummary(sweetFades: true, crossfade: true, seconds: 3), sweet)
        let fixed = MobileSettingsView.transitionSummary(sweetFades: false, crossfade: true, seconds: 3)
        XCTAssertNotNil(fixed)
        XCTAssertNotEqual(fixed, sweet)
    }

    func testChangingAlbumsNeedsAGestureThatChangesSongs() {
        XCTAssertTrue(MobileGesturePreferences.default.canChangeSongs)
        var gestures = MobileGesturePreferences.default
        gestures.swipeHorizontalAction = .none
        XCTAssertFalse(gestures.canChangeSongs)
        gestures.doubleTapAction = .nextPreviousTrack
        XCTAssertTrue(gestures.canChangeSongs)
    }

    func testSearchingSettingsForAPurchaseLeadsToStudioPass() {
        let shown = String(localized: "Restore Purchases").lowercased()
        for typed in ["restore", "restore purchases", "purchase", shown] {
            XCTAssertTrue(MobileSettingsView.matches(typed, MobileSettingsView.studioPassWords), typed)
        }
        XCTAssertFalse(MobileSettingsView.matches("equalizer", MobileSettingsView.studioPassWords))
    }
}

import SonoKeepCore
import SwiftUI
import UIKit
import XCTest
@testable import SonoKeep

/// The pages of the library, the search, the tag editor and the instruments.
@MainActor
final class MobileLibraryPagesTests: XCTestCase {
    private func views<V: UIView>(in view: UIView, as type: V.Type) -> [V] {
        view.subviews.flatMap { child -> [V] in
            let own = (child as? V).map { [$0] } ?? []
            return own + views(in: child, as: type)
        }
    }

    func testProgressAppearsOnlyWhenTheWorkTakesLonger() async throws {
        let connected = await eventually { !UIApplication.shared.connectedScenes.isEmpty }
        XCTAssertTrue(connected)
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 390, height: 600)
        window.rootViewController = UIHostingController(rootView: MobileLateView { MobileRowPressFeedback() })
        window.isHidden = false
        defer { window.isHidden = true }
        window.layoutIfNeeded()
        XCTAssertTrue(views(in: window, as: MobileRowPressFeedback.PressView.self).isEmpty, "Nothing shows at once")

        let appeared = await eventually {
            window.layoutIfNeeded()
            return !self.views(in: window, as: MobileRowPressFeedback.PressView.self).isEmpty
        }
        XCTAssertTrue(appeared)
    }
}

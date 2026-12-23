import SwiftUI
import UIKit
import XCTest
@testable import SonoKeep

/// Rows with a colour of their own must answer a press like every other row on the system.
@MainActor
final class MobileListRowTests: XCTestCase {
    private func descendants<V: UIView>(of view: UIView, as type: V.Type) -> [V] {
        view.subviews.flatMap { child -> [V] in
            let own = (child as? V).map { [$0] } ?? []
            return own + descendants(of: child, as: type)
        }
    }

    func testRowsWithTheirOwnColourTurnGreyWhilePressed() async throws {
        let list = MobileList {
            Button("One") {}
            Button("Two") {}
        }
        // Without a scene a window is never drawn, and its rows never learn that they are pressed.
        let connected = await waitUntil(timeout: 10) { !UIApplication.shared.connectedScenes.isEmpty }
        XCTAssertTrue(connected)
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 390, height: 600)
        window.rootViewController = UIHostingController(rootView: list)
        window.isHidden = false
        defer { window.isHidden = true }

        var rows: [(cell: UICollectionViewCell, feedback: MobileRowPressFeedback.PressView)] = []
        let appeared = await waitUntil(timeout: 10) {
            window.layoutIfNeeded()
            rows = self.descendants(of: window, as: UICollectionViewCell.self).compactMap { cell in
                self.descendants(of: cell, as: MobileRowPressFeedback.PressView.self).first.map { (cell, $0) }
            }
            return rows.count == 2
        }
        XCTAssertTrue(appeared, "Each row has its own feedback, found \(rows.count)")
        let first = try XCTUnwrap(rows.first)
        let second = try XCTUnwrap(rows.last)
        XCTAssertEqual(first.feedback.alpha, 0)
        XCTAssertEqual(first.feedback.bounds.size, first.cell.bounds.size, "The whole row turns grey")

        first.cell.isHighlighted = true
        let pressed = await waitUntil(timeout: 5) {
            window.layoutIfNeeded()
            return first.feedback.alpha == 1
        }
        let highlighted = first.cell.configurationState.isHighlighted
        let hasHandler = first.cell.configurationUpdateHandler != nil
        XCTAssertTrue(pressed, "\(type(of: first.cell)), highlighted: \(highlighted), handler: \(hasHandler)")
        XCTAssertEqual(second.feedback.alpha, 0, "Only the row under the finger")

        first.cell.isHighlighted = false
        let released = await waitUntil(timeout: 5) {
            window.layoutIfNeeded()
            return first.feedback.alpha == 0
        }
        XCTAssertTrue(released)
    }
}

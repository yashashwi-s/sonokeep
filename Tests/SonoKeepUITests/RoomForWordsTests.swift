import AppKit
import SwiftUI
import XCTest
@testable import SonoKeepUI

/// Words that are longer in another language get the room they need. No window is opened here.
@MainActor
final class RoomForWordsTests: XCTestCase {
    private func size(_ view: some View) -> CGSize { NSHostingView(rootView: view).fittingSize }

    private func box(_ width: CGFloat) -> some View { Color.clear.frame(width: width, height: 20) }

    func testAPopUpKeepsItsWidthAndGrowsForLongWords() {
        XCTAssertEqual(size(WideEnough(minWidth: 180) { box(120) }), CGSize(width: 180, height: 20))
        XCTAssertEqual(size(WideEnough(minWidth: 180) { box(240) }), CGSize(width: 240, height: 20))
    }

    func testButtonsStandBelowEachOtherOnlyWhenTheyAreTooWide() {
        XCTAssertEqual(size(SettingsRowButtons { box(140); box(130) }), CGSize(width: 278, height: 20))
        XCTAssertEqual(size(SettingsRowButtons { box(205); box(200) }), CGSize(width: 205, height: 48))
    }

    /// A row offers its buttons less than they need. They must not give way.
    func testButtonsAreNotSqueezed() {
        let row = HStack {
            Text(verbatim: String(repeating: "word ", count: 60))
            SettingsRowButtons { box(140); box(130) }.background(GeometryReader { space in
                Color.clear.preference(key: WidthKey.self, value: space.size.width)
            })
        }
        var width: CGFloat = 0
        let host = NSHostingView(rootView: row.frame(width: 540).onPreferenceChange(WidthKey.self) { new in
            MainActor.assumeIsolated { width = new }
        })
        host.frame = CGRect(x: 0, y: 0, width: 540, height: 200)
        host.layoutSubtreeIfNeeded()
        XCTAssertEqual(width, 278)
    }

    private struct WidthKey: PreferenceKey {
        static let defaultValue: CGFloat = 0
        static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
    }
}

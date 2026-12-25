import AppKit
import SwiftUI
import XCTest
import SonoKeepTestSupport
@testable import SonoKeepCore
@testable import SonoKeepUI

/// Small faults of the sheets and of the panes in Settings.
@MainActor
final class SheetsAndSettingsTests: XCTestCase {
    /// The section was on its page, but the search did not know it.
    func testTheSearchInSettingsFindsSetupsAndSkins() {
        for words in ["sktheme", "sksetup", "skins"] {
            let found = SettingsSearchResult.matches(words)
            XCTAssertTrue(found.contains { $0.pane == .libraryAndBackups && $0.section == "Portable Setup & Shareable Skins" }, words)
        }
    }

    /// The search asks for the translated heading, so in other languages it did not find this one.
    func testTheMarkedSectionsOfAppearanceAreTranslated() throws {
        let repository = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let source = try String(contentsOf: repository.appendingPathComponent("Sources/SonoKeepUI/Settings/PreferencesView.swift"), encoding: .utf8)
        XCTAssertFalse(source.contains(".id(\"Text & Spacing\")"))
        XCTAssertFalse(source.contains("highlightedSection == \""))
    }

    /// "Desactivado" had room for seven letters and broke into two lines.
    func testALongWordBesideASliderStaysInOneLine() {
        func size(_ text: String) -> NSSize {
            NSHostingView(rootView: HStack { SettingsReadout(text: text, minWidth: 46) }.frame(width: 46)).fittingSize
        }
        XCTAssertEqual(size("Desactivado").height, size("Off").height, accuracy: 0.5)
        XCTAssertGreaterThan(NSHostingView(rootView: SettingsReadout(text: "Desactivado", minWidth: 46)).fittingSize.width, 50)
    }
}

import SwiftUI
import UIKit
import XCTest
@testable import SonoKeep

/// Words that did not fit: names in segments, titles between two buttons, and buttons too low for a finger.
@MainActor
final class MobileCutOffTextTests: XCTestCase {
    private let languages = ["en", "de", "es", "fr", "ja", "ko", "zh-Hans"]

    private func word(_ key: String, _ language: String) throws -> String {
        let path = try XCTUnwrap(Bundle.main.path(forResource: language, ofType: "lproj"))
        return try XCTUnwrap(Bundle(path: path)).localizedString(forKey: key, value: nil, table: nil)
    }

    private func width(_ text: String, size: CGFloat, weight: UIFont.Weight) -> CGFloat {
        (text as NSString).size(withAttributes: [.font: UIFont.systemFont(ofSize: size, weight: weight)]).width
    }

    private struct Tabs: View {
        let names: [String]
        @State private var chosen = 0

        var body: some View {
            Picker("Tabs", selection: $chosen) {
                ForEach(names.indices, id: \.self) { Text(verbatim: names[$0]).tag($0) }
            }
            .mobileSegments()
        }
    }

    private func segments(in view: UIView) -> [UISegmentedControl] {
        view.subviews.flatMap { child in
            ((child as? UISegmentedControl).map { [$0] } ?? []) + segments(in: child)
        }
    }

    private func showsSegments(_ names: [String], width: CGFloat) async throws -> Bool {
        for _ in 0..<500 where UIApplication.shared.connectedScenes.isEmpty {
            try await Task.sleep(for: .milliseconds(20))
        }
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: width, height: 200)
        window.rootViewController = UIHostingController(rootView: Tabs(names: names))
        window.isHidden = false
        window.layoutIfNeeded()
        try await Task.sleep(for: .milliseconds(150))
        window.layoutIfNeeded()
        defer {
            window.isHidden = true
            window.rootViewController = nil
        }
        return !segments(in: window).isEmpty
    }

    func testSegmentsBecomeAMenuWhenANameDoesNotFit() async throws {
        let short = try await showsSegments(["Bühne", "Zeit", "Rest"], width: 288)
        XCTAssertTrue(short, "Three short names stay segments")
        // Together these three would fit. The segments are equally wide, so the long one would be cut.
        let long = try await showsSegments(["Auriculares de botón pequeños", "A", "B"], width: 288)
        XCTAssertFalse(long, "A name wider than its segment needs the menu")
    }

    func testTheTabsOfDiscoverFitTheNarrowestPhoneInEveryLanguage() throws {
        let segment: CGFloat = (320 - 32) / 3
        for language in languages {
            for key in ["Mood Map", "Journey", "Mixes"] {
                let name = try word(key, language)
                XCTAssertLessThan(width(name, size: 13, weight: .semibold), segment - 6, "\(language): \(name)")
            }
        }
    }

    func testTitlesOfThePlaylistEditorsFitBetweenTheirButtons() throws {
        for language in languages {
            let cancel = width(try word("Cancel", language), size: 17, weight: .regular)
            let save = width(try word("Save", language), size: 17, weight: .semibold)
            for key in ["Edit Playlist", "Edit Smart Playlist", "Smart Playlist"] {
                let title = try word(key, language)
                let room: CGFloat = 390 - 32 - 16 - cancel - save
                XCTAssertLessThan(width(title, size: 17, weight: .semibold), room, "\(language): \(title)")
            }
        }
    }

    func testTitlesOfTheLyricsTimerAndANewCopyFitBetweenTheirButtons() throws {
        for language in languages {
            let cancel = width(try word("Cancel", language), size: 17, weight: .regular)
            for (key, button) in [("Tap to Sync", "Save .lrc"), ("New Accession Card", "Save")] {
                let title = try word(key, language)
                let room: CGFloat = 375 - 32 - 16 - cancel - width(try word(button, language), size: 17, weight: .semibold)
                XCTAssertLessThan(width(title, size: 17, weight: .semibold), room, "\(language): \(title)")
            }
        }
    }

    func testPlayAndShuffleAreHighEnoughForAFinger() {
        for language in ["de", "ja"] {
            let bar = MobilePlayShuffleBar(onPlay: {}, onShuffle: {})
                .environment(\.locale, Locale(identifier: language))
                .environment(\.horizontalSizeClass, .compact)
            let size = UIHostingController(rootView: bar).sizeThatFits(in: CGSize(width: 343, height: 1_000))
            XCTAssertGreaterThanOrEqual(size.height, 43.5, language)
        }
    }
}

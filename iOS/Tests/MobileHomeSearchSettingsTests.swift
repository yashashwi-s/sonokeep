import Combine
import SonoKeepCore
import SwiftUI
import UIKit
import XCTest
@testable import SonoKeep

/// Repairs from reading Home, Search, Settings, the looks and the store line by line.
@MainActor
final class MobileHomeSearchSettingsTests: XCTestCase {
    private func eventually(_ condition: () -> Bool) async -> Bool {
        for _ in 0..<500 {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return condition()
    }

    // MARK: - Home and Search

    /// Like Home and Search: the page itself never reads which songs were chosen, only the sheet does.
    private struct Page: View {
        let store: MobileLibraryStore
        let chosen: PassthroughSubject<[UUID], Never>
        @State private var trackIDs: [UUID]?
        @State private var tracks: [Track]?

        var body: some View {
            Color.clear
                .onReceive(chosen) { trackIDs = $0 }
                .modifier(ChosenSongSheets(trackIDs: $trackIDs, tracks: $tracks, store: store))
        }
    }

    private func titles(in controller: UIViewController?) -> [String] {
        guard let controller else { return [] }
        return [controller.navigationItem.title].compactMap { $0 } + controller.children.flatMap { titles(in: $0) }
    }

    func testTheFirstSheetOfAPageKnowsItsSongs() async throws {
        let store = MobileLibraryStore(database: try LibraryDatabase.inMemory(), inMemory: true)
        let connected = await eventually { !UIApplication.shared.connectedScenes.isEmpty }
        XCTAssertTrue(connected)
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let chosen = PassthroughSubject<[UUID], Never>()
        let root = UIHostingController(rootView: Page(store: store, chosen: chosen))
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
        window.rootViewController = root
        window.isHidden = false
        defer { window.isHidden = true }
        window.layoutIfNeeded()
        try await Task.sleep(for: .milliseconds(200))

        chosen.send([UUID(), UUID(), UUID()])
        let title = String(localized: "Add \(MobileLibraryFormatting.songCountLabel(3))")
        let opened = await eventually { self.titles(in: root.presentedViewController).contains(title) }
        XCTAssertTrue(opened, "\(titles(in: root.presentedViewController))")
    }
}

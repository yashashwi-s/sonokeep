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

    func testAPinnedPlaylistWithoutATitleShowsItsName() {
        var pinned = MobilePinnedHomeSection(source: .manualPlaylist(UUID()), title: "Running")
        XCTAssertEqual(pinned.shownTitle(named: "Gym"), "Running")
        pinned.title = " "
        XCTAssertEqual(pinned.shownTitle(named: "Gym"), "Gym")
    }

    func testTheTitleOnHomeFollowsANewNameOfThePlaylistButNotATypedOne() async throws {
        let store = MobileLibraryStore(database: try LibraryDatabase.inMemory(), inMemory: true)
        var running = try await store.createManualPlaylist(name: "Running", trackIDs: [])
        var gym = try await store.createManualPlaylist(name: "Gym", trackIDs: [])
        store.updateHomeCustomization(MobileHomeCustomizationStore(pinnedSections: [
            MobilePinnedHomeSection(source: .manualPlaylist(running.id), title: "Running"),
            MobilePinnedHomeSection(source: .manualPlaylist(gym.id), title: "My own title")
        ]))
        var smart = SmartPlaylist(name: "Loud", rootGroup: SmartRuleGroup(children: []))
        try await store.upsertSmartPlaylist(smart)
        var config = store.homeConfig
        config.addSmartPlaylist(id: smart.id, title: smart.name)
        store.updateHomeConfig(config)

        running.name = "Morning Run"
        try await store.updateManualPlaylistDetails(running)
        gym.name = "Weights"
        try await store.updateManualPlaylistDetails(gym)
        smart.name = "Quiet"
        try await store.upsertSmartPlaylist(smart)

        XCTAssertEqual(store.homeCustomization.pinnedSections.map(\.title), ["Morning Run", "My own title"])
        let section = store.homeConfig.sections.first { $0.kind == .smartPlaylist(smart.id) }
        XCTAssertEqual(section?.customTitle, "Quiet")
    }

    // MARK: - Looks

    func testAnotherSettingAfterANewLookKeepsTheTimeOfTheLook() {
        let start = MobileStudioSettings(updatedAt: Date(timeIntervalSince1970: 1_000))
        let evening = Date(timeIntervalSince1970: 5_000)

        var newLook = start
        newLook.look.scheme = .dark
        let first = newLook.stamped(after: start, lastLook: nil, now: evening)
        XCTAssertEqual(first.updatedAt, evening)

        // The window still has the old time. The letter index is not part of the look.
        var noLetters = newLook
        noLetters.showAlphabetIndex = false
        let second = noLetters.stamped(after: newLook, lastLook: first.updatedAt, now: Date(timeIntervalSince1970: 9_000))
        XCTAssertEqual(second.updatedAt, evening, "An older look of the Mac would replace the new one at the next sync")
        XCTAssertFalse(second.showAlphabetIndex)
    }

    func testALookFromTheMacKeepsItsOwnTime() {
        let start = MobileStudioSettings(updatedAt: Date(timeIntervalSince1970: 1_000))
        var fromMac = start
        fromMac.look.scheme = .dark
        fromMac.updatedAt = Date(timeIntervalSince1970: 7_000)
        let stored = fromMac.stamped(after: start, lastLook: Date(timeIntervalSince1970: 5_000))
        XCTAssertEqual(stored.updatedAt, fromMac.updatedAt)
    }

    func testWithoutANewLookThereIsNoNewTime() {
        let start = MobileStudioSettings()
        var badges = start
        badges.badges.rating = true
        XCTAssertNil(badges.stamped(after: start, lastLook: nil).updatedAt)
    }

    func testTheChoicesOfTheStudioAreTranslated() throws {
        for language in ["de", "es", "fr", "ja", "ko", "zh-Hans"] {
            let path = try XCTUnwrap(Bundle.main.path(forResource: language, ofType: "lproj"))
            let bundle = try XCTUnwrap(Bundle(path: path))
            for word in SmartShelfVisibility.allCases.map(\.rawValue.capitalized) + ["iPad Workspace"] {
                let shown = bundle.localizedString(forKey: word, value: nil, table: nil)
                XCTAssertNotEqual(shown, word, language)
            }
        }
    }
}

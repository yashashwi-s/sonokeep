import SonoKeepCore
import SonoKeepIntegrations
import XCTest
@testable import SonoKeep

/// What somebody finds when the app starts again.
@MainActor
final class MobileRound9AgainTests: XCTestCase {
    private var folder: URL!
    private var suite = ""

    override func setUp() async throws {
        suite = "audio.sonokeep.tests.round9again.\(UUID().uuidString)"
        folder = FileManager.default.temporaryDirectory.appendingPathComponent(suite, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: folder)
        UserDefaults.standard.removePersistentDomain(forName: suite)
    }

    private func makeDefaults() throws -> UserDefaults {
        try XCTUnwrap(UserDefaults(suiteName: suite))
    }

    private func song(_ title: String) -> Track {
        Track(filePath: "/Music/\(title).flac", format: .flac, title: title, artists: ["Artist"], album: "Album")
    }

    /// The app was started before the first unlock and read nothing. The next change was saved over everything.
    func testStationsServersAndStudioPassAreReadAgainAfterTheFirstUnlock() throws {
        let defaults = try makeDefaults()
        let radio = MobileRadioStore(userDefaults: defaults)
        let servers = MobileOpenSubsonicStore(userDefaults: defaults, cacheDirectory: folder)
        let supporter = SupporterStoreManager(userDefaults: defaults, startStoreKitListeners: false)
        XCTAssertTrue(servers.profiles.isEmpty)
        XCTAssertFalse(supporter.isSupporter)

        // What had been saved before the restart can be read from now on.
        XCTAssertTrue(MobileRadioStore(userDefaults: defaults).addCustomStation(
            name: "Mine", streamURL: "https://radio.example.com/live"
        ))
        _ = try MobileOpenSubsonicStore(userDefaults: defaults, cacheDirectory: folder).addOrUpdateProfile(
            name: "Home", serverURL: "https://music.example.com", username: "me", password: ""
        )
        SupporterStoreManager(userDefaults: defaults, startStoreKitListeners: false)
            .setEntitlementForTesting(SupporterEntitlement(isSupporter: true))

        radio.readSavedAgain()
        servers.readSavedAgain()
        supporter.readSavedAgain()
        XCTAssertEqual(servers.profiles.map(\.name), ["Home"])
        XCTAssertTrue(supporter.isSupporter)

        let builtIn = try XCTUnwrap(radio.stations.first(where: \.isBuiltIn))
        radio.toggleFavorite(builtIn.id)
        let next = MobileRadioStore(userDefaults: defaults)
        XCTAssertTrue(next.stations.contains { $0.name == "Mine" })
    }

    /// iPadOS forgets what a window stored when the app is swiped away.
    func testANewWindowStartsWithTheLayoutChosenLast() throws {
        let last = try JSONEncoder().encode(StudioListeningPreferences(
            iPadArrangement: .reading, iPadSplitRatio: 0.6, iPadDockHeight: .studio
        ))
        var listening = StudioListeningPreferences()
        StudioWindowLayout.saved(window: nil, last: last)?.apply(to: &listening)
        XCTAssertEqual(listening.iPadArrangement, .reading)
        XCTAssertEqual(listening.iPadSplitRatio, 0.6, accuracy: 0.001)
        XCTAssertEqual(listening.iPadDockHeight, .studio)

        let own = try JSONEncoder().encode(StudioListeningPreferences(iPadArrangement: .player))
        XCTAssertEqual(StudioWindowLayout.saved(window: own, last: last)?.arrangement, .player)
        XCTAssertEqual(StudioWindowLayout.saved(window: Data("?".utf8), last: last)?.arrangement, .reading)
        XCTAssertNil(StudioWindowLayout.saved(window: nil, last: nil))
    }
}

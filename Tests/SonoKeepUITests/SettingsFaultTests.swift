import AppKit
import CoreSpotlight
import XCTest
import SonoKeepTestSupport
@testable import SonoKeepCore
@testable import SonoKeepIntegrations
@testable import SonoKeepUI

/// What Settings switches on, and what happens to it later.
@MainActor
final class SettingsFaultTests: XCTestCase {
    private var folder: URL!
    private var state: AppState!

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("SonoKeepSettings-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        state = AppState(
            appDataDirectory: folder.appendingPathComponent("Data"), inMemory: false, launchOverrides: LaunchOverrides(suppressOnboarding: true)
        )
        await state.ensureBootstrapped()
    }

    override func tearDown() async throws {
        OpenSubsonicBridgeCoordinator.shared.stopServer()
        state = nil
        if let folder { try? FileManager.default.removeItem(at: folder) }
    }

    /// The server kept the closed library: apps on the network saw no songs any more, while Settings said "Running".
    func testTheNetworkServerFollowsToAnotherLibrary() async throws {
        try await state.database.upsertTracks([
            Track(filePath: "/Records/a.flac", format: .flac, title: "One", artists: ["Before"], album: "A")
        ])
        await state.startOpenSubsonicLANServer(port: 0, username: "me", password: "secret")
        let bridge = OpenSubsonicBridgeCoordinator.shared
        XCTAssertTrue(bridge.isServerRunning)
        let address = try XCTUnwrap(URL(string: "http://127.0.0.1:\(bridge.activeServerPort)"))
        let client = OpenSubsonicClient(baseURL: address, username: "me", password: "secret")
        let before = try await client.getArtists()
        XCTAssertEqual(before.map(\.name), ["Before"])

        let other = try state.createNewLibrary(name: "Other")
        let opened = await state.switchLibrary(to: other)
        XCTAssertTrue(opened.succeeded)
        try await state.database.upsertTracks([
            Track(filePath: "/Records/b.flac", format: .flac, title: "Two", artists: ["After"], album: "B")
        ])
        XCTAssertTrue(bridge.isServerRunning)
        let after = try await client.getArtists()
        XCTAssertEqual(after.map(\.name), ["After"])
    }

    /// Switching Spotlight off emptied it, switching it on again left it empty.
    func testAllSongsReturnToSpotlight() async throws {
        try await state.database.upsertTracks(MacRobot.songs(5))
        await state.reloadTracksFromDatabase()
        let index = CountingSpotlight()
        let done = try await SpotlightReindex.run(state, into: SpotlightIndexer(backing: index), chunkSize: 2)
        XCTAssertEqual(done.indexed, 5)
        XCTAssertEqual(done.total, 5)
        XCTAssertEqual(index.songs, 5)
        XCTAssertEqual(index.clearings, 0)
    }

    /// Switched off while the songs were still being written, after Settings had been closed: they stayed in Spotlight.
    func testSwitchingSpotlightOffStopsTheRun() async throws {
        let state = try XCTUnwrap(self.state)
        try await state.database.upsertTracks(MacRobot.songs(5))
        await state.reloadTracksFromDatabase()
        let index = CountingSpotlight()
        let done = try await SpotlightReindex.run(state, into: SpotlightIndexer(backing: index), chunkSize: 2) { _, _ in
            state.preferences.spotlightIndexingEnabled = false
        }
        XCTAssertEqual(done.indexed, 2)
        XCTAssertEqual(index.clearings, 1)
    }

    /// "Albums" in the first choice of a view counted the 60 songs of the preview: "5 albums" for 20,000 songs.
    func testTheStartingViewCountsAllAlbums() {
        let sample = MacRobot.songs(60)
        let preview = StartingViewPreviewSnapshot.build(from: sample, totalTrackCountOverride: 20_000, totalAlbumCountOverride: 1_700)
        XCTAssertEqual(preview.totalTrackCount, 20_000)
        XCTAssertEqual(preview.totalAlbumCount, 1_700)
        XCTAssertLessThanOrEqual(StartingViewPreviewSnapshot.build(from: sample).totalAlbumCount, 60)
    }

    /// ReplayGain in the status bar and in ⌘K switched the equalizer off, or to another preset, while a rule had chosen it.
    func testReplayGainLeavesTheEqualizerAlone() throws {
        let state = try XCTUnwrap(self.state)
        XCTAssertFalse(state.preferences.eqEnabled)
        state.currentTrack = Track(filePath: "/Records/a.flac", format: .flac, title: "One", artists: ["A"], album: "A", genres: ["Jazz"])
        state.addGenreEQRule(genreName: "Jazz", presetID: "bass_boost")
        let equalizer = state.playbackEngine.equalizer
        let gains = equalizer.graphicGainsDb
        XCTAssertTrue(equalizer.isEnabled)
        XCTAssertTrue(gains.contains { $0 != 0 })
        var settings = state.preferences.replayGain
        settings.mode = .track
        state.updateReplayGainSettings(settings)
        XCTAssertEqual(state.playbackEngine.replayGainSettings.mode, .track)
        XCTAssertTrue(equalizer.isEnabled)
        XCTAssertEqual(equalizer.graphicGainsDb, gains)
    }

    /// Opened from inside Now Playing, the other library got the page and the layout of the one that was left written into its
    /// own settings. When it could not be opened after all, they stayed there.
    func testAnotherLibraryKeepsItsPageWhenItIsOpenedFromNowPlaying() async throws {
        let state = try XCTUnwrap(self.state)
        let other = try state.createNewLibrary(name: "Other")
        let file = URL(fileURLWithPath: other.directoryPath).appendingPathComponent("library.sqlite")
        var own = AppPreferences()
        own.activeLayoutID = WorkspaceLayout.albumsID
        own.activeLayoutPreset = .gallery
        own.lastDestinationKey = SidebarDestination.albums.persistenceKey
        own.lastShowColumnBrowser = true
        own.lastShowInspector = true
        let before = try LibraryDatabase(url: file)
        try await before.savePreferences(own)
        await before.close()

        state.destination = .artists
        state.showColumnBrowser = false
        state.enterNowPlaying()
        XCTAssertTrue(state.isInNowPlaying)
        state.onBeforeSwitchTeardownForTesting = { [weak state] in state?.isScanning = true }
        let opened = await state.switchLibrary(to: other)
        state.onBeforeSwitchTeardownForTesting = nil
        state.isScanning = false
        XCTAssertFalse(opened.succeeded)

        let after = try LibraryDatabase(url: file)
        let kept = try await after.fetchPreferences()
        await after.close()
        XCTAssertEqual(kept.activeLayoutID, WorkspaceLayout.albumsID)
        XCTAssertEqual(kept.activeLayoutPreset, .gallery)
        XCTAssertEqual(kept.lastDestinationKey, SidebarDestination.albums.persistenceKey)
        XCTAssertEqual(kept.lastShowColumnBrowser, true)
        XCTAssertEqual(kept.lastShowInspector, true)
    }

    /// The layouts of the library before stayed on screen. The next change wrote one of them into the other library, and
    /// that library's own layouts were only there after the next start.
    func testEveryLibraryShowsItsOwnLayouts() async throws {
        let state = try XCTUnwrap(self.state)
        let first = try XCTUnwrap(state.activeLibraryEntry)
        state.editWorkspace { $0.showStatusBar = true }
        _ = await state.saveCurrentAsLayout(name: "Mine")
        await state.waitForPendingSavesForTesting()
        let window = state.makeSecondaryBrowserState()
        XCTAssertEqual(window.activeLayout.name, "Mine")

        let other = try state.createNewLibrary(name: "Other")
        let opened = await state.switchLibrary(to: other)
        XCTAssertTrue(opened.succeeded, opened.errorMessage ?? "")
        for shown in [state, window] {
            XCTAssertFalse(shown.savedLayouts.contains { $0.name == "Mine" })
            XCTAssertEqual(shown.activeLayout.id, WorkspaceLayout.songsID)
            XCTAssertFalse(shown.studioWorkspace.showStatusBar)
            XCTAssertFalse(shown.canUndoStudio)
        }
        window.editWorkspace { $0.showAlphabetIndex = true }
        await window.waitForPendingSavesForTesting()
        await state.waitForPendingSavesForTesting()
        let written = try await state.database.fetchSavedLayouts()
        XCTAssertFalse(written.contains { $0.name == "Mine" }, "Written into the other library")

        let back = await state.switchLibrary(to: first)
        XCTAssertTrue(back.succeeded, back.errorMessage ?? "")
        for shown in [state, window] {
            XCTAssertEqual(shown.activeLayout.name, "Mine")
            XCTAssertTrue(shown.studioWorkspace.showStatusBar)
            XCTAssertFalse(shown.studioWorkspace.showAlphabetIndex)
        }
    }

    /// "*.flac, " was saved and written back as "*.flac" while somebody thought about the next pattern.
    func testPatternsStayAsTypedWhileTheyAreSaved() {
        let typed = "*.flac, "
        XCTAssertEqual(SourcePatternField.patterns(in: typed), ["*.flac"])
        XCTAssertEqual(SourcePatternField.text(for: ["*.flac"], typed: typed), typed)
        XCTAssertEqual(SourcePatternField.text(for: ["*.mp3", "Live/*"], typed: typed), "*.mp3, Live/*")
        XCTAssertEqual(SourcePatternField.text(for: [], typed: typed), "")
    }

    /// Settings showed the first name again after it was opened anew, though the server wanted another one.
    func testTheNetworkServerRemembersItsUserName() async throws {
        let bridge = OpenSubsonicBridgeCoordinator.shared
        await state.startOpenSubsonicLANServer(port: 0, username: "anna", password: "secret")
        XCTAssertTrue(bridge.isServerRunning)
        XCTAssertEqual(bridge.activeUsername, "anna")
    }

    /// The high-contrast widget is free, and a profile saved without the Studio Pass forgot it.
    func testAProfileKeepsTheFreeWidget() throws {
        let state = try XCTUnwrap(self.state)
        state.preferences.syncedStudioWidgetSkin = .highContrastOLED
        XCTAssertEqual(state.saveCurrentAsSyncedStudioProfile(named: "Night").widgetSkin, .highContrastOLED)
        state.preferences.syncedStudioWidgetSkin = .vinylSleeve
        XCTAssertEqual(state.saveCurrentAsSyncedStudioProfile(named: "Pass").widgetSkin, .standard)
    }

    /// The lists of layouts always said Control-Command-1 to 4, also after other keys or none were chosen under Shortcuts.
    func testTheLayoutsShowTheKeysTheyHave() {
        let keys = ShortcutKeyCombo(keyCode: 97, modifierBits: ShortcutKeyCombo.commandBit | ShortcutKeyCombo.controlBit)
        XCTAssertEqual(
            state.shortcutText(for: .songs), SonoKeepCommandID.switchLayout2.defaultShortcutAssignment?.combo?.displayString
        )
        XCTAssertEqual(state.assignShortcut(keys, scope: .app, for: .switchLayout2), .assigned)
        XCTAssertEqual(state.shortcutText(for: .songs), keys.displayString)
        state.clearShortcut(for: .switchLayout2)
        XCTAssertNil(state.shortcutText(for: .songs))
    }

    /// These menu commands were missing from the list, so a recorded shortcut took their keys without a word.
    func testKeysOfMenuCommandsAreNotGivenAway() {
        let command = ShortcutKeyCombo.commandBit, option = ShortcutKeyCombo.optionBit
        let control = ShortcutKeyCombo.controlBit, shift = ShortcutKeyCombo.shiftBit
        for (key, held) in [(UInt32(8), command | shift), (35, control | option), (15, command | option | shift)] {
            let outcome = state.assignShortcut(ShortcutKeyCombo(keyCode: key, modifierBits: held), scope: .app, for: .toggleAutoDJ)
            guard case .reservedSystem = outcome else {
                XCTFail("Key \(key) was given away")
                continue
            }
        }
    }
}

private final class CountingSpotlight: SpotlightIndexBacking, @unchecked Sendable {
    private let lock = NSLock()
    private var counts = (songs: 0, clearings: 0)
    var songs: Int { lock.withLock { counts.songs } }
    var clearings: Int { lock.withLock { counts.clearings } }

    func indexSearchableItems(_ items: [CSSearchableItem]) async throws { lock.withLock { counts.songs += items.count } }
    func deleteSearchableItems(withIdentifiers identifiers: [String]) async throws {}
    func deleteSearchableItems(withDomainIdentifiers domainIdentifiers: [String]) async throws { lock.withLock { counts.clearings += 1 } }
}

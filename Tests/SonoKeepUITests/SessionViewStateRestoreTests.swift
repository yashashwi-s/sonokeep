import Foundation
import XCTest
@testable import SonoKeepCore
@testable import SonoKeepMetadata
@testable import SonoKeepUI

@MainActor
final class SessionViewStateRestoreTests: XCTestCase {
    private var tempDir: URL!

    override func setUp() async throws {
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("SonoKeepSessionRestoreTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        if let tempDir {
            try? FileManager.default.removeItem(at: tempDir)
        }
    }

    func testAllSidebarDestinationCasesRoundTripPersistenceKey() {
        let manualID = UUID()
        let smartID = UUID()
        let sourceID = UUID()
        let deviceID = UUID()

        let destinations: [SidebarDestination] = [
            .allTracks,
            .inbox,
            .albums,
            .artists,
            .genres,
            .classical,
            .folders,
            .yearsAndDecades,
            .hiResAndFormats,
            .recentlyAdded,
            .tagWorkbench,
            .libraryHealth,
            .duplicateFinder,
            .genreCleanup,
            .virtualTags,
            .cueAndConverter,
            .importExport,
            .eqAndDSP,
            .radio,
            .insights(.overview),
            .insights(.yearInReview),
            .devices,
            .device(deviceID),
            .playQueue,
            .manualPlaylist(manualID),
            .smartPlaylist(smartID),
            .source(sourceID)
        ]

        for dest in destinations {
            let key = dest.persistenceKey
            XCTAssertEqual(SidebarDestination(persistenceKey: key), dest, "Failed round-trip for key \(key)")
        }
        XCTAssertNil(SidebarDestination(persistenceKey: "unknownDestination"))
        XCTAssertNil(SidebarDestination(persistenceKey: "manualPlaylist:not-a-uuid"))
    }

    func testLegacy100PreferencesWithoutSessionFieldsDecodesAndRestoresLayoutPreset() async throws {
        let appDataDir = tempDir.appendingPathComponent("AppData-Legacy100", isDirectory: true)
        try FileManager.default.createDirectory(at: appDataDir, withIntermediateDirectories: true)
        let dbURL = appDataDir.appendingPathComponent("library.sqlite")

        // Simulate a 1.0.0 database where only activeLayoutPreset = .gallery was saved (no new session fields).
        let db = try LibraryDatabase(url: dbURL)
        let legacyPrefs = AppPreferences(
            activeLayoutPreset: .gallery,
            lastDestinationKey: nil,
            lastShowColumnBrowser: nil,
            lastShowInspector: nil,
            lastSortSpec: nil
        )
        try await db.savePreferences(legacyPrefs)
        db.closeSynchronously()

        // Also confirm raw JSON lacking the new keys decodes cleanly without crashing.
        let minimalLegacyJSON = #"{"hasCompletedOnboarding":true,"activeLayoutPreset":"gallery"}"#.data(using: .utf8)!
        let decodedLegacy = try JSONDecoder().decode(AppPreferences.self, from: minimalLegacyJSON)
        XCTAssertEqual(decodedLegacy.activeLayoutPreset, .gallery)
        XCTAssertNil(decodedLegacy.lastDestinationKey)
        XCTAssertNil(decodedLegacy.lastShowColumnBrowser)
        XCTAssertNil(decodedLegacy.lastShowInspector)
        XCTAssertNil(decodedLegacy.lastSortSpec)

        let relaunched = AppState(
            appDataDirectory: appDataDir,
            inMemory: false,
            launchOverrides: LaunchOverrides(suppressOnboarding: true)
        )
        await relaunched.bootstrap()
        defer { relaunched.database.closeSynchronously() }

        XCTAssertEqual(relaunched.preferences.activeLayoutPreset, .gallery)
        XCTAssertEqual(relaunched.destination, .albums)
        XCTAssertFalse(relaunched.showColumnBrowser)
        XCTAssertFalse(relaunched.showInspector)
    }

    func testQuitAndRelaunchRestoresDestinationLayoutPresetTogglesAndSort() async throws {
        let appDataDir = tempDir.appendingPathComponent("AppData-Albums", isDirectory: true)

        // Session 1: User selects Gallery preset, switches to Albums, toggles inspector on, sets custom sort.
        let session1 = AppState(
            appDataDirectory: appDataDir,
            inMemory: false,
            launchOverrides: LaunchOverrides(suppressOnboarding: true)
        )
        await session1.bootstrap()

        session1.applyLayoutPreset(.gallery)
        session1.destination = .albums
        session1.showColumnBrowser = false
        session1.showInspector = true
        session1.sortSpec = TrackSortSpec(field: "year", ascending: false)

        // Allow debounced persistence to write cleanly (and simulate quit).
        try await Task.sleep(nanoseconds: 250_000_000)
        session1.database.closeSynchronously()

        // Session 2: Fresh AppState on the same DB must restore exact session state.
        let session2 = AppState(
            appDataDirectory: appDataDir,
            inMemory: false,
            launchOverrides: LaunchOverrides(suppressOnboarding: true)
        )
        await session2.bootstrap()
        defer { session2.database.closeSynchronously() }

        XCTAssertEqual(session2.preferences.activeLayoutPreset, .gallery)
        XCTAssertEqual(session2.destination, .albums)
        XCTAssertEqual(session2.showColumnBrowser, false)
        XCTAssertEqual(session2.showInspector, true)
        XCTAssertEqual(session2.sortSpec, TrackSortSpec(field: "year", ascending: false))
        let activeTab = try XCTUnwrap(session2.tabs.first(where: { $0.id == session2.activeTabID }))
        XCTAssertEqual(activeTab.destination, .albums)
        XCTAssertEqual(activeTab.title, "Albums")
    }

    func testQuitAndRelaunchRestoresManualPlaylistAndSyncedTabTitle() async throws {
        let appDataDir = tempDir.appendingPathComponent("AppData-Playlist", isDirectory: true)

        let session1 = AppState(
            appDataDirectory: appDataDir,
            inMemory: false,
            launchOverrides: LaunchOverrides(suppressOnboarding: true)
        )
        await session1.bootstrap()

        let playlist = ManualPlaylist(name: "Late Night Jazz", trackIDs: [])
        try await session1.database.upsertManualPlaylist(playlist)
        session1.manualPlaylists = try await session1.database.fetchManualPlaylists()

        session1.destination = .manualPlaylist(playlist.id)
        session1.showColumnBrowser = true
        session1.showInspector = true
        session1.sortSpec = TrackSortSpec(field: "title", ascending: false)

        session1.flushPendingSessionViewStateSynchronously()
        session1.database.closeSynchronously()

        let session2 = AppState(
            appDataDirectory: appDataDir,
            inMemory: false,
            launchOverrides: LaunchOverrides(suppressOnboarding: true)
        )
        await session2.bootstrap()
        defer { session2.database.closeSynchronously() }

        XCTAssertEqual(session2.destination, .manualPlaylist(playlist.id))
        XCTAssertEqual(session2.showColumnBrowser, true)
        XCTAssertEqual(session2.showInspector, true)
        XCTAssertEqual(session2.sortSpec, TrackSortSpec(field: "title", ascending: false))
        let activeTab = try XCTUnwrap(session2.tabs.first(where: { $0.id == session2.activeTabID }))
        XCTAssertEqual(activeTab.destination, .manualPlaylist(playlist.id))
        XCTAssertEqual(activeTab.title, "Late Night Jazz")
    }

    func testQuitAndRelaunchRestoresOnlineSourceAndFallsBackWhenDriveRemoved() async throws {
        let appDataDir = tempDir.appendingPathComponent("AppData-Source", isDirectory: true)
        let sourceDir = tempDir.appendingPathComponent("ExternalDriveMusic", isDirectory: true)
        try FileManager.default.createDirectory(at: sourceDir, withIntermediateDirectories: true)

        let session1 = AppState(
            appDataDirectory: appDataDir,
            inMemory: false,
            launchOverrides: LaunchOverrides(suppressOnboarding: true)
        )
        await session1.bootstrap()

        let source = LibrarySource(name: "External SSD", rootPath: sourceDir.path, isOnline: true)
        try await session1.database.upsertSource(source)
        session1.sources = try await session1.database.fetchSources()
        session1.destination = .source(source.id)

        session1.flushPendingSessionViewStateSynchronously()
        session1.database.closeSynchronously()

        // While drive is online in DB, relaunch restores .source(source.id) and tab title "External SSD"
        // without blocking MainActor on synchronous filesystem stat calls.
        let sessionOnline = AppState(
            appDataDirectory: appDataDir,
            inMemory: false,
            launchOverrides: LaunchOverrides(suppressOnboarding: true)
        )
        await sessionOnline.bootstrap()
        XCTAssertEqual(sessionOnline.destination, .source(source.id))
        let onlineTab = try XCTUnwrap(sessionOnline.tabs.first(where: { $0.id == sessionOnline.activeTabID }))
        XCTAssertEqual(onlineTab.title, "External SSD")

        // Simulate source marked offline in DB (e.g. unmounted external drive or disconnected NAS).
        var offlineSource = source
        offlineSource.isOnline = false
        try await sessionOnline.database.upsertSource(offlineSource)
        sessionOnline.database.closeSynchronously()

        let sessionOffline = AppState(
            appDataDirectory: appDataDir,
            inMemory: false,
            launchOverrides: LaunchOverrides(suppressOnboarding: true)
        )
        await sessionOffline.bootstrap()
        defer { sessionOffline.database.closeSynchronously() }

        XCTAssertEqual(sessionOffline.destination, .allTracks)
        let offlineTab = try XCTUnwrap(sessionOffline.tabs.first(where: { $0.id == sessionOffline.activeTabID }))
        XCTAssertEqual(offlineTab.destination, .allTracks)
        XCTAssertEqual(offlineTab.title, "All Tracks")
    }

    func testRelaunchFallsBackToAllTracksWhenSavedManualOrSmartPlaylistWasDeleted() async throws {
        let appDataDir = tempDir.appendingPathComponent("AppData-DeletedPlaylists", isDirectory: true)

        // Manual playlist deleted
        do {
            let session1 = AppState(
                appDataDirectory: appDataDir,
                inMemory: false,
                launchOverrides: LaunchOverrides(suppressOnboarding: true)
            )
            await session1.bootstrap()

            let playlist = ManualPlaylist(name: "Temporary Mix", trackIDs: [])
            try await session1.database.upsertManualPlaylist(playlist)
            session1.manualPlaylists = try await session1.database.fetchManualPlaylists()
            session1.destination = .manualPlaylist(playlist.id)

            session1.flushPendingSessionViewStateSynchronously()
            try await session1.database.deleteManualPlaylist(id: playlist.id)
            session1.database.closeSynchronously()

            let session2 = AppState(
                appDataDirectory: appDataDir,
                inMemory: false,
                launchOverrides: LaunchOverrides(suppressOnboarding: true)
            )
            await session2.bootstrap()
            XCTAssertEqual(session2.destination, .allTracks)
            let activeTab = try XCTUnwrap(session2.tabs.first(where: { $0.id == session2.activeTabID }))
            XCTAssertEqual(activeTab.destination, .allTracks)
            XCTAssertEqual(activeTab.title, "All Tracks")

            // Smart playlist deleted
            let smart = SmartPlaylist(name: "Temp Smart", rootGroup: SmartRuleGroup(matchMode: .all, children: []))
            try await session2.database.upsertSmartPlaylist(smart)
            session2.smartPlaylists = try await session2.database.fetchSmartPlaylists()
            session2.destination = .smartPlaylist(smart.id)
            session2.flushPendingSessionViewStateSynchronously()
            try await session2.database.deleteSmartPlaylist(id: smart.id)
            session2.database.closeSynchronously()

            let session3 = AppState(
                appDataDirectory: appDataDir,
                inMemory: false,
                launchOverrides: LaunchOverrides(suppressOnboarding: true)
            )
            await session3.bootstrap()
            defer { session3.database.closeSynchronously() }
            XCTAssertEqual(session3.destination, .allTracks)
            let tab3 = try XCTUnwrap(session3.tabs.first(where: { $0.id == session3.activeTabID }))
            XCTAssertEqual(tab3.destination, .allTracks)
            XCTAssertEqual(tab3.title, "All Tracks")
        }
    }

    func testSecondaryWindowChangesDoNotOverwritePrimarySessionState() async throws {
        let appDataDir = tempDir.appendingPathComponent("AppData-SecondaryWindow", isDirectory: true)

        let primary = AppState(
            appDataDirectory: appDataDir,
            inMemory: false,
            launchOverrides: LaunchOverrides(suppressOnboarding: true)
        )
        await primary.bootstrap()

        primary.destination = .genres
        primary.showColumnBrowser = false
        primary.showInspector = true
        primary.flushPendingSessionViewStateSynchronously()

        let secondary = primary.makeSecondaryBrowserState()
        secondary.destination = .classical
        secondary.showColumnBrowser = true
        secondary.showInspector = false
        // Bug #5: Focus and Gallery presets must take effect locally in secondary windows without overwriting primary!
        secondary.applyLayoutPreset(.focus)
        XCTAssertEqual(secondary.preferences.activeLayoutPreset, .focus)
        XCTAssertNotEqual(primary.preferences.activeLayoutPreset, .focus)

        secondary.applyLayoutPreset(.gallery)
        XCTAssertEqual(secondary.preferences.activeLayoutPreset, .gallery)
        XCTAssertEqual(secondary.destination, .albums)
        XCTAssertNotEqual(primary.preferences.activeLayoutPreset, .gallery)

        // Updating primary preferences must not clobber the secondary window's local layout preset
        primary.preferences.textSize = .large
        XCTAssertEqual(secondary.preferences.activeLayoutPreset, .gallery)
        XCTAssertEqual(secondary.preferences.textSize, .large)

        try await Task.sleep(nanoseconds: 250_000_000)

        primary.database.closeSynchronously()

        let relaunched = AppState(
            appDataDirectory: appDataDir,
            inMemory: false,
            launchOverrides: LaunchOverrides(suppressOnboarding: true)
        )
        await relaunched.bootstrap()
        defer { relaunched.database.closeSynchronously() }

        XCTAssertEqual(relaunched.destination, .genres)
        XCTAssertEqual(relaunched.showColumnBrowser, false)
        XCTAssertEqual(relaunched.showInspector, true)
        XCTAssertNotEqual(relaunched.preferences.activeLayoutPreset, .gallery)
        XCTAssertNotEqual(relaunched.preferences.activeLayoutPreset, .focus)
    }
}

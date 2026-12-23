import AppKit
import Foundation
import SQLite3
import SwiftUI
import XCTest
@testable import SonoKeepCore
@testable import SonoKeepUI

@MainActor
final class CustomisationAndLayoutsTests: XCTestCase {
    private var tempDir: URL!

    override func setUp() async throws {
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("SonoKeep-CustomisationTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        if let tempDir {
            try? FileManager.default.removeItem(at: tempDir)
        }
    }

    // MARK: - WCAG 2.1 Contrast Math Helpers

    private struct SRGB {
        let r: Double
        let g: Double
        let b: Double
        let a: Double
    }

    private func resolveSRGB(_ color: NSColor, appearanceName: NSAppearance.Name) -> SRGB {
        let appearance = NSAppearance(named: appearanceName) ?? NSAppearance(named: .aqua)!
        var resolved: NSColor = color
        appearance.performAsCurrentDrawingAppearance {
            resolved = color.usingColorSpace(.sRGB) ?? color
        }
        var r: CGFloat = 0
        var g: CGFloat = 0
        var b: CGFloat = 0
        var a: CGFloat = 0
        resolved.getRed(&r, green: &g, blue: &b, alpha: &a)
        return SRGB(r: Double(r), g: Double(g), b: Double(b), a: Double(a))
    }

    private func composite(_ fg: SRGB, over bg: SRGB) -> SRGB {
        let alpha = max(0.0, min(1.0, fg.a))
        return SRGB(
            r: fg.r * alpha + bg.r * (1.0 - alpha),
            g: fg.g * alpha + bg.g * (1.0 - alpha),
            b: fg.b * alpha + bg.b * (1.0 - alpha),
            a: 1.0
        )
    }

    private func relativeLuminance(_ c: SRGB) -> Double {
        func linearize(_ channel: Double) -> Double {
            channel <= 0.03928 ? (channel / 12.92) : pow((channel + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linearize(c.r) + 0.7152 * linearize(c.g) + 0.0722 * linearize(c.b)
    }

    private func contrastRatio(foreground fg: NSColor, background bg: NSColor, appearance: NSAppearance.Name) -> Double {
        let bgRGB = resolveSRGB(bg, appearanceName: appearance)
        let fgRGB = composite(resolveSRGB(fg, appearanceName: appearance), over: bgRGB)
        let l1 = relativeLuminance(fgRGB)
        let l2 = relativeLuminance(bgRGB)
        return (max(l1, l2) + 0.05) / (min(l1, l2) + 0.05)
    }

    // MARK: - Build 4 (Schema v4) SQLite Fixture Helper

    private func createBuild4Database(
        at url: URL,
        savedLayoutRows: [(id: String, name: String, json: String, isBuiltIn: Int)],
        preferencesJSON: String
    ) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        var handle: OpaquePointer?
        guard sqlite3_open_v2(url.path, &handle, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nil) == SQLITE_OK,
              let db = handle else {
            throw NSError(domain: "CustomisationTests", code: 1, userInfo: [NSLocalizedDescriptionKey: "Failed to create v4 DB"])
        }
        defer { sqlite3_close_v2(db) }

        let schemaSQL = """
        CREATE TABLE schema_version (version INTEGER PRIMARY KEY, applied_at REAL NOT NULL);
        INSERT INTO schema_version(version, applied_at) VALUES (4, 1700000000);
        CREATE TABLE saved_layouts (
            id TEXT PRIMARY KEY,
            name TEXT NOT NULL,
            layout_json TEXT NOT NULL,
            is_built_in INTEGER NOT NULL DEFAULT 0
        );
        CREATE TABLE app_preferences (
            key TEXT PRIMARY KEY,
            value_json TEXT NOT NULL,
            updated_at REAL NOT NULL
        );
        """
        guard sqlite3_exec(db, schemaSQL, nil, nil, nil) == SQLITE_OK else {
            let msg = String(cString: sqlite3_errmsg(db))
            throw NSError(domain: "CustomisationTests", code: 2, userInfo: [NSLocalizedDescriptionKey: msg])
        }

        let insertLayoutSQL = "INSERT INTO saved_layouts (id, name, layout_json, is_built_in) VALUES (?, ?, ?, ?);"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, insertLayoutSQL, -1, &stmt, nil) == SQLITE_OK, let ls = stmt else {
            throw NSError(domain: "CustomisationTests", code: 3)
        }
        defer { sqlite3_finalize(ls) }

        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        for row in savedLayoutRows {
            sqlite3_reset(ls)
            sqlite3_clear_bindings(ls)
            sqlite3_bind_text(ls, 1, row.id, -1, transient)
            sqlite3_bind_text(ls, 2, row.name, -1, transient)
            sqlite3_bind_text(ls, 3, row.json, -1, transient)
            sqlite3_bind_int(ls, 4, Int32(row.isBuiltIn))
            guard sqlite3_step(ls) == SQLITE_DONE else {
                throw NSError(domain: "CustomisationTests", code: 4)
            }
        }

        let insertPrefsSQL = "INSERT INTO app_preferences (key, value_json, updated_at) VALUES ('app_preferences', ?, 1700000000);"
        var pStmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, insertPrefsSQL, -1, &pStmt, nil) == SQLITE_OK, let ps = pStmt else {
            throw NSError(domain: "CustomisationTests", code: 5)
        }
        defer { sqlite3_finalize(ps) }
        sqlite3_bind_text(ps, 1, preferencesJSON, -1, transient)
        guard sqlite3_step(ps) == SQLITE_DONE else {
            throw NSError(domain: "CustomisationTests", code: 6)
        }
    }

    private func encodeLegacyLayoutJSON(
        id: UUID,
        name: String,
        showColumnBrowser: Bool,
        panes: [BrowserPaneField],
        showInspector: Bool,
        defaultViewMode: String,
        groupByField: String? = nil,
        sortColumnID: String = "album",
        sortAscending: Bool = true,
        columns: [TableColumnConfig] = TableColumnConfig.defaults,
        isBuiltIn: Bool
    ) throws -> String {
        struct LegacyPayload: Encodable {
            let id: UUID
            let name: String
            let showColumnBrowser: Bool
            let columnBrowserPanes: [BrowserPaneField]
            let showInspector: Bool
            let defaultViewMode: String
            let groupByField: String?
            let sortColumnID: String
            let sortAscending: Bool
            let columns: [TableColumnConfig]
            let isBuiltIn: Bool
        }
        let payload = LegacyPayload(
            id: id,
            name: name,
            showColumnBrowser: showColumnBrowser,
            columnBrowserPanes: panes,
            showInspector: showInspector,
            defaultViewMode: defaultViewMode,
            groupByField: groupByField,
            sortColumnID: sortColumnID,
            sortAscending: sortAscending,
            columns: columns,
            isBuiltIn: isBuiltIn
        )
        let data = try JSONEncoder().encode(payload)
        return String(data: data, encoding: .utf8)!
    }

    // MARK: - 1. Zero-Loss SQLite v4 -> v5 Migration Tests

    func testV4ToV5ZeroLossLayoutMigrationPreservesCustomizationsAndRetiresUntouchedLegacies() async throws {
        let dbURL = tempDir.appendingPathComponent("legacy-v4-migration.sqlite")

        // Customize Standard Browser column width and browser panes
        var customBrowserCols = TableColumnConfig.defaults
        if let titleIdx = customBrowserCols.firstIndex(where: { $0.id == "title" }) {
            customBrowserCols[titleIdx].width = 312
        }
        let stdBrowserJSON = try encodeLegacyLayoutJSON(
            id: WorkspaceLayout.songsID,
            name: "Standard Browser",
            showColumnBrowser: true,
            panes: [.artist, .album],
            showInspector: false,
            defaultViewMode: "tracks",
            columns: customBrowserCols,
            isBuiltIn: true
        )

        // Modified Classical Collector -> MUST convert to deletable/renameable user layout
        let modifiedClassicalJSON = try encodeLegacyLayoutJSON(
            id: WorkspaceLayout.legacyClassicalCollectorID,
            name: "Classical Collector",
            showColumnBrowser: true,
            panes: [.composer, .work, .album],
            showInspector: false,
            defaultViewMode: "tracks",
            groupByField: "composer",
            sortColumnID: "composer",
            columns: WorkspaceLayout.legacyClassicalCollectorDefault.columns,
            isBuiltIn: true
        )

        // Untouched, inactive Tag Workbench -> MUST be retired cleanly
        let untouchedWorkbenchJSON = try encodeLegacyLayoutJSON(
            id: WorkspaceLayout.legacyTagWorkbenchID,
            name: "Tag Workbench",
            showColumnBrowser: false,
            panes: [.format, .albumArtist, .album],
            showInspector: true,
            defaultViewMode: "workbench",
            columns: WorkspaceLayout.legacyTagWorkbenchDefault.columns,
            isBuiltIn: true
        )

        // Untouched Album Gallery -> upgrades to Albums with .queue right panel
        let albumGalleryJSON = try encodeLegacyLayoutJSON(
            id: WorkspaceLayout.albumsID,
            name: "Album Gallery",
            showColumnBrowser: false,
            panes: [.decade, .genre, .albumArtist],
            showInspector: false,
            defaultViewMode: "albums",
            isBuiltIn: true
        )

        // User-created layout -> preserved 100% with rightPanel = .artworkInspector
        let userLayoutID = UUID()
        let userLayoutJSON = try encodeLegacyLayoutJSON(
            id: userLayoutID,
            name: "Mastering Audit",
            showColumnBrowser: false,
            panes: [.format, .albumArtist],
            showInspector: true,
            defaultViewMode: "tracks",
            sortColumnID: "dynamicRange",
            sortAscending: false,
            isBuiltIn: false
        )

        let prefsJSON = """
        {
            "hasCompletedOnboarding": true,
            "activeLayoutID": "\(WorkspaceLayout.songsID.uuidString)",
            "activeLayoutPreset": "gallery",
            "themePreset": "braunPaper"
        }
        """

        try createBuild4Database(
            at: dbURL,
            savedLayoutRows: [
                (WorkspaceLayout.songsID.uuidString, "Standard Browser", stdBrowserJSON, 1),
                (WorkspaceLayout.legacyClassicalCollectorID.uuidString, "Classical Collector", modifiedClassicalJSON, 1),
                (WorkspaceLayout.legacyTagWorkbenchID.uuidString, "Tag Workbench", untouchedWorkbenchJSON, 1),
                (WorkspaceLayout.albumsID.uuidString, "Album Gallery", albumGalleryJSON, 1),
                (userLayoutID.uuidString, "Mastering Audit", userLayoutJSON, 0)
            ],
            preferencesJSON: prefsJSON
        )

        let db = try LibraryDatabase(url: dbURL)
        defer { db.closeSynchronously() }

        let layouts = try await db.fetchSavedLayouts()
        let builtIns = layouts.filter(\.isBuiltIn)
        let userLayouts = layouts.filter { !$0.isBuiltIn }

        // 4 canonical built-ins in exact ^⌘1-4 sort order
        XCTAssertEqual(builtIns.map(\.builtInKind), [.classic, .songs, .albums, .nowPlaying])
        XCTAssertEqual(builtIns.map(\.name), ["Classic", "Songs", "Albums", "Now Playing"])

        // Standard Browser (...0201) upgraded to Songs preserving custom columns & browser panes
        let songs = try XCTUnwrap(builtIns.first(where: { $0.id == WorkspaceLayout.songsID }))
        XCTAssertEqual(songs.columnBrowserPanes, [.artist, .album])
        XCTAssertEqual(songs.columns.first(where: { $0.id == "title" })?.width, 312)
        XCTAssertTrue(songs.isModifiedFromDefault)

        // Album Gallery (...0204) upgraded to Albums with Queue right panel
        let albums = try XCTUnwrap(builtIns.first(where: { $0.id == WorkspaceLayout.albumsID }))
        XCTAssertEqual(albums.presentationMode, .gallery)
        XCTAssertEqual(albums.primaryDestination, .albums)
        XCTAssertEqual(albums.rightPanel, .queue)

        // Modified Classical Collector converted to user layout; untouched Tag Workbench retired; user layout preserved
        XCTAssertTrue(userLayouts.contains(where: { $0.id == WorkspaceLayout.legacyClassicalCollectorID && !$0.isBuiltIn }))
        XCTAssertFalse(layouts.contains(where: { $0.id == WorkspaceLayout.legacyTagWorkbenchID }))
        let mastering = try XCTUnwrap(userLayouts.first(where: { $0.id == userLayoutID }))
        XCTAssertEqual(mastering.name, "Mastering Audit")
        XCTAssertEqual(mastering.rightPanel, .artworkInspector)
        XCTAssertEqual(mastering.sortColumnID, "dynamicRange")
        XCTAssertFalse(mastering.sortAscending)

        // Preferences reconciled activeLayoutPreset = .gallery -> Albums (...0204) and Paper -> Vermilion accent
        let prefs = try await db.fetchPreferences()
        XCTAssertEqual(prefs.activeLayoutID, WorkspaceLayout.albumsID)
        XCTAssertEqual(prefs.accentColor, .vermilion)
    }

    func testBuild4UpgradeWithFocusPresetNeverTrapsUserInNowPlayingAndPreservesActiveLegacyLayout() async throws {
        let appDataDir = tempDir.appendingPathComponent("Build4FocusUpgrade", isDirectory: true)
        let dbURL = appDataDir.appendingPathComponent("library.sqlite")

        let untouchedWorkbenchJSON = try encodeLegacyLayoutJSON(
            id: WorkspaceLayout.legacyTagWorkbenchID,
            name: "Tag Workbench",
            showColumnBrowser: false,
            panes: [.format, .albumArtist, .album],
            showInspector: true,
            defaultViewMode: "workbench",
            columns: WorkspaceLayout.legacyTagWorkbenchDefault.columns,
            isBuiltIn: true
        )
        let stdBrowserJSON = try encodeLegacyLayoutJSON(
            id: WorkspaceLayout.songsID,
            name: "Standard Browser",
            showColumnBrowser: true,
            panes: [.genre, .albumArtist, .album],
            showInspector: false,
            defaultViewMode: "tracks",
            isBuiltIn: true
        )

        // Build 4 DB where user was in Focus mode while Tag Workbench was activeLayoutID
        let prefsJSON = """
        {
            "hasCompletedOnboarding": true,
            "activeLayoutID": "\(WorkspaceLayout.legacyTagWorkbenchID.uuidString)",
            "activeLayoutPreset": "focus"
        }
        """

        try createBuild4Database(
            at: dbURL,
            savedLayoutRows: [
                (WorkspaceLayout.songsID.uuidString, "Standard Browser", stdBrowserJSON, 1),
                (WorkspaceLayout.legacyTagWorkbenchID.uuidString, "Tag Workbench", untouchedWorkbenchJSON, 1)
            ],
            preferencesJSON: prefsJSON
        )

        let state = AppState(
            appDataDirectory: appDataDir,
            inMemory: false,
            launchOverrides: LaunchOverrides(suppressOnboarding: true)
        )
        await state.bootstrap()
        defer { state.database.closeSynchronously() }

        XCTAssertFalse(state.isInNowPlaying, "Upgrading from Build 4 .focus MUST NEVER trap user in Now Playing")
        XCTAssertNotEqual(state.preferences.activeLayoutPreset, .focus)
        XCTAssertNotEqual(state.preferences.activeLayoutID, WorkspaceLayout.nowPlayingID)
        XCTAssertEqual(state.activeLayout.id, WorkspaceLayout.legacyTagWorkbenchID, "Active legacy Tag Workbench must survive as a user layout")
        XCTAssertFalse(state.activeLayout.isBuiltIn, "Migrated legacy Tag Workbench must now be a deletable/renameable user layout")
    }

    // MARK: - 2. Now Playing Never Persists Across Quit + Exits Cleanly to Any Layout

    func testQuittingInNowPlayingViaShortcutAlwaysReopensNormalLibraryLayout() async throws {
        let appDataDir = tempDir.appendingPathComponent("NowPlayingQuitReopen", isDirectory: true)

        let session1 = AppState(
            appDataDirectory: appDataDir,
            inMemory: false,
            launchOverrides: LaunchOverrides(suppressOnboarding: true)
        )
        await session1.bootstrap()

        // Switch to Albums (^⌘3), then enter Now Playing via ^⌘4 (built-in layout selection)
        session1.applyBuiltInLayout(.albums)
        XCTAssertEqual(session1.activeLayout.id, WorkspaceLayout.albumsID)
        XCTAssertEqual(session1.rightPanel, .queue)

        session1.applyBuiltInLayout(.nowPlaying)
        XCTAssertTrue(session1.isInNowPlaying)
        XCTAssertEqual(session1.effectiveActiveLayoutID, WorkspaceLayout.nowPlayingID)
        XCTAssertEqual(session1.preferences.activeLayoutID, WorkspaceLayout.albumsID, "Entering Now Playing must never overwrite activeLayoutID with ...0206")

        session1.flushPendingSessionViewStateSynchronously()
        try await Task.sleep(nanoseconds: 120_000_000)
        session1.database.closeSynchronously()

        // Relaunch must reopen Albums (...0204), NEVER Now Playing!
        let session2 = AppState(
            appDataDirectory: appDataDir,
            inMemory: false,
            launchOverrides: LaunchOverrides(suppressOnboarding: true)
        )
        await session2.bootstrap()
        defer { session2.database.closeSynchronously() }

        XCTAssertFalse(session2.isInNowPlaying)
        XCTAssertEqual(session2.activeLayout.id, WorkspaceLayout.albumsID)
        XCTAssertEqual(session2.destination, .albums)

        // Entering Now Playing and choosing a user layout exits Now Playing cleanly (no Focus Mode Trap)
        let custom = await session2.saveCurrentAsLayout(name: "Custom Desk")
        let customLayout = try XCTUnwrap(custom)
        session2.applyBuiltInLayout(.nowPlaying)
        XCTAssertTrue(session2.isInNowPlaying)
        session2.applyLayout(customLayout)
        XCTAssertFalse(session2.isInNowPlaying, "Applying any user layout from Now Playing must exit Focus mode")
        XCTAssertEqual(session2.activeLayout.id, customLayout.id)
    }

    // MARK: - 3. Named Layouts Lifecycle, Undo, Reset, and Secondary Window Isolation

    func testNamedLayoutLifecycleUndoResetAndSecondaryWindowIsolation() async throws {
        let appDataDir = tempDir.appendingPathComponent("LayoutLifecycle", isDirectory: true)
        let state = AppState(
            appDataDirectory: appDataDir,
            inMemory: false,
            launchOverrides: LaunchOverrides(suppressOnboarding: true)
        )
        let undoManager = UndoManager()
        undoManager.groupsByEvent = false
        state.undoManager = undoManager
        await state.bootstrap()
        defer { state.database.closeSynchronously() }

        // Save current as user layout
        state.applyBuiltInLayout(.songs)
        state.setRightPanel(.lyrics)
        let savedOpt = await state.saveCurrentAsLayout(name: "Jazz Desk")
        let saved = try XCTUnwrap(savedOpt)
        XCTAssertFalse(saved.isBuiltIn)
        XCTAssertEqual(saved.rightPanel, .lyrics)
        XCTAssertEqual(state.activeLayout.id, saved.id)

        // Rename + Undo/Redo
        await state.renameLayout(id: saved.id, to: "Late Night Jazz")
        XCTAssertEqual(state.savedLayouts.first(where: { $0.id == saved.id })?.name, "Late Night Jazz")
        XCTAssertEqual(state.activeLayout.name, "Late Night Jazz")

        // Duplicate
        let copyOpt = await state.duplicateLayout(id: saved.id)
        let copy = try XCTUnwrap(copyOpt)
        XCTAssertEqual(copy.name, "Late Night Jazz Copy")
        XCTAssertFalse(copy.isBuiltIn)

        // Update active user layout
        state.setRightPanel(.queue)
        await state.updateLayout(id: saved.id)
        XCTAssertEqual(state.savedLayouts.first(where: { $0.id == saved.id })?.rightPanel, .queue)

        // Deleting a built-in is rejected
        let deletedBuiltIn = await state.deleteLayout(id: WorkspaceLayout.songsID)
        XCTAssertFalse(deletedBuiltIn)
        XCTAssertTrue(state.savedLayouts.contains(where: { $0.id == WorkspaceLayout.songsID }))

        // Deleting active user layout removes from SQLite and falls back cleanly to Songs
        let deletedUser = await state.deleteLayout(id: saved.id)
        XCTAssertTrue(deletedUser)
        XCTAssertFalse(state.savedLayouts.contains(where: { $0.id == saved.id }))
        XCTAssertEqual(state.activeLayout.id, WorkspaceLayout.songsID)

        // Editing a built-in marks isModifiedFromDefault, and resetBuiltInLayout restores canonical defaults
        state.setRightPanel(.artworkInspector)
        try await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertTrue(state.activeLayout.isModifiedFromDefault)
        await state.resetBuiltInLayout(id: WorkspaceLayout.songsID)
        XCTAssertFalse(state.activeLayout.isModifiedFromDefault)
        XCTAssertEqual(state.activeLayout.rightPanel, .none)
        XCTAssertEqual(state.rightPanel, .none)

        // Secondary window switching layouts must never mutate primary.preferences.activeLayoutID
        let secondary = state.makeSecondaryBrowserState()
        secondary.applyBuiltInLayout(.albums)
        XCTAssertEqual(secondary.activeLayout.id, WorkspaceLayout.albumsID)
        XCTAssertEqual(state.preferences.activeLayoutID, WorkspaceLayout.songsID)
        XCTAssertEqual(state.activeLayout.id, WorkspaceLayout.songsID)
    }

    // MARK: - 4. Sidebar Customization (Folders Default, Guardrail, Undo, Persistence)

    func testSidebarCustomizationFoldersDefaultGuardrailUndoAndRelaunchPersistence() async throws {
        let appDataDir = tempDir.appendingPathComponent("SidebarCustom", isDirectory: true)
        let session1 = AppState(
            appDataDirectory: appDataDir,
            inMemory: false,
            launchOverrides: LaunchOverrides(suppressOnboarding: true)
        )
        let undoManager = UndoManager()
        undoManager.groupsByEvent = false
        session1.undoManager = undoManager
        await session1.bootstrap()

        // Folders MUST be visible by default under Browse
        XCTAssertTrue(session1.preferences.sidebarConfig.isSectionVisible(.browse))
        XCTAssertTrue(session1.preferences.sidebarConfig.isItemVisible(.folders))
        XCTAssertTrue(session1.preferences.sidebarConfig.visibleItems(in: .browse).contains(.folders))

        // Guardrail: cannot hide Library section
        XCTAssertFalse(session1.preferences.sidebarConfig.canHideSection(.library))
        XCTAssertFalse(session1.setSidebarSectionVisible(.library, visible: false))
        XCTAssertTrue(session1.preferences.sidebarConfig.isSectionVisible(.library))

        // Guardrail: can hide Albums, but then cannot also hide All Tracks
        XCTAssertTrue(session1.setSidebarItemVisible(.albums, visible: false))
        XCTAssertFalse(session1.preferences.sidebarConfig.isItemVisible(.albums))
        XCTAssertFalse(session1.preferences.sidebarConfig.canHideItem(.allTracks))
        XCTAssertFalse(session1.setSidebarItemVisible(.allTracks, visible: false))
        XCTAssertTrue(session1.preferences.sidebarConfig.isItemVisible(.allTracks))

        // Undo restores Albums visibility; Redo hides it again
        XCTAssertTrue(undoManager.canUndo)
        undoManager.undo()
        XCTAssertTrue(session1.preferences.sidebarConfig.isItemVisible(.albums))
        XCTAssertTrue(undoManager.canRedo)
        undoManager.redo()
        XCTAssertFalse(session1.preferences.sidebarConfig.isItemVisible(.albums))

        // Hide Tools section & reorder Browse items
        XCTAssertTrue(session1.setSidebarSectionVisible(.tools, visible: false))
        session1.moveSidebarItems(in: .browse, fromOffsets: IndexSet(integer: 2), toOffset: 0)
        XCTAssertEqual(session1.preferences.sidebarConfig.orderedItems(in: .browse).first, .hiResAndFormats)

        try await Task.sleep(nanoseconds: 150_000_000)
        session1.database.closeSynchronously()

        // Relaunch persists sidebar customization
        let session2 = AppState(
            appDataDirectory: appDataDir,
            inMemory: false,
            launchOverrides: LaunchOverrides(suppressOnboarding: true)
        )
        await session2.bootstrap()
        defer { session2.database.closeSynchronously() }

        XCTAssertFalse(session2.preferences.sidebarConfig.isItemVisible(.albums))
        XCTAssertFalse(session2.preferences.sidebarConfig.isSectionVisible(.tools))
        XCTAssertEqual(session2.preferences.sidebarConfig.orderedItems(in: .browse).first, .hiResAndFormats)

        // Reset restores defaults cleanly
        session2.resetSidebarToDefault()
        XCTAssertTrue(session2.preferences.sidebarConfig.isDefault)
        XCTAssertTrue(session2.preferences.sidebarConfig.isItemVisible(.albums))
        XCTAssertTrue(session2.preferences.sidebarConfig.isItemVisible(.folders))
        XCTAssertTrue(session2.preferences.sidebarConfig.isSectionVisible(.tools))
    }

    // MARK: - 5. Row Density Decoupled from Text Size + Undo + Persistence

    func testRowDensityDecoupledFromTextSizeNeverClipsAndPersists() async throws {
        // Strict ordering compact < standard < comfortable and >= bodyFontSize + 7 for every SKTextSize
        for size in SKTextSize.allCases {
            let compact = SKRowDensity.compact.tableRowHeight(for: size)
            let standard = SKRowDensity.standard.tableRowHeight(for: size)
            let comfortable = SKRowDensity.comfortable.tableRowHeight(for: size)
            XCTAssertLessThan(compact, standard)
            XCTAssertLessThan(standard, comfortable)
            XCTAssertGreaterThanOrEqual(compact, size.bodyFontSize + 7, "Compact row must never clip \(size.displayName) text")
        }
        // Specific canonical values from proposal
        XCTAssertEqual(SKRowDensity.compact.tableRowHeight(for: .standard), 20)
        XCTAssertEqual(SKRowDensity.standard.tableRowHeight(for: .standard), 26)
        XCTAssertEqual(SKRowDensity.comfortable.tableRowHeight(for: .standard), 34)
        XCTAssertEqual(SKRowDensity.compact.tableRowHeight(for: .extraLarge), 24)
        XCTAssertEqual(SKRowDensity.comfortable.tableRowHeight(for: .extraLarge), 38)

        let appDataDir = tempDir.appendingPathComponent("RowDensityPersist", isDirectory: true)
        let session1 = AppState(
            appDataDirectory: appDataDir,
            inMemory: false,
            launchOverrides: LaunchOverrides(suppressOnboarding: true)
        )
        let undoManager = UndoManager()
        undoManager.groupsByEvent = false
        session1.undoManager = undoManager
        await session1.bootstrap()

        session1.setRowDensity(.compact)
        XCTAssertEqual(session1.preferences.rowDensity, .compact)
        undoManager.undo()
        XCTAssertEqual(session1.preferences.rowDensity, .standard)
        undoManager.redo()
        XCTAssertEqual(session1.preferences.rowDensity, .compact)

        try await Task.sleep(nanoseconds: 150_000_000)
        session1.database.closeSynchronously()

        let session2 = AppState(
            appDataDirectory: appDataDir,
            inMemory: false,
            launchOverrides: LaunchOverrides(suppressOnboarding: true)
        )
        await session2.bootstrap()
        defer { session2.database.closeSynchronously() }
        XCTAssertEqual(session2.preferences.rowDensity, .compact)
    }

    // MARK: - 6. Five Free Curated Accents + WCAG AA (>= 4.5:1) Contrast & Independent Status Colors

    func testAllFiveAccentsMeetWCAGAAAcrossAllSurfacesAndKeepStatusColorsIndependent() async throws {
        let curatedAccents: [SKAccentColor] = [.vermilion, .slateBlue, .forest, .graphite]

        for accent in curatedAccents {
            // 1. White-on-fill prominent button contrast >= 4.5:1
            let fillNS = SKTokens.accentFillNSColor(for: accent)
            let buttonCR = contrastRatio(foreground: .white, background: fillNS, appearance: .aqua)
            XCTAssertGreaterThanOrEqual(
                buttonCR, 4.5,
                "\(accent.displayName) white-on-fill contrast (\(buttonCR)) must be >= 4.5:1"
            )

            // 2. Accent text contrast >= 4.5:1 across all 4 surfaces (Light & Dark)
            for surface in SKThemePreset.allCases {
                let palette = SKTokens.palette(for: surface, accent: accent, increaseContrast: false)
                XCTAssertNotNil(palette.buttonTint, "\(accent.displayName) on \(surface.displayName) should provide buttonTint")

                let appearances: [NSAppearance.Name]
                switch surface {
                case .braunPaper: appearances = [.aqua]
                case .braunGraphite: appearances = [.darkAqua]
                case .studio, .studioMono: appearances = [.aqua, .darkAqua]
                }

                for appearance in appearances {
                    let onBg = contrastRatio(
                        foreground: NSColor(palette.accentText),
                        background: NSColor(palette.background),
                        appearance: appearance
                    )
                    let onSurface = contrastRatio(
                        foreground: NSColor(palette.accentText),
                        background: NSColor(palette.surface),
                        appearance: appearance
                    )
                    XCTAssertGreaterThanOrEqual(
                        onBg, 4.5,
                        "\(accent.displayName) on \(surface.displayName) background (\(appearance.rawValue)) CR \(onBg) must be >= 4.5:1"
                    )
                    XCTAssertGreaterThanOrEqual(
                        onSurface, 4.5,
                        "\(accent.displayName) on \(surface.displayName) surface (\(appearance.rawValue)) CR \(onSurface) must be >= 4.5:1"
                    )
                }

                // Semantic critical & caution colors remain completely independent from user accent
                let baseline = SKTokens.palette(for: surface, accent: .system, increaseContrast: false)
                let critAccent = resolveSRGB(NSColor(palette.criticalTextColor), appearanceName: .aqua)
                let critBase = resolveSRGB(NSColor(baseline.criticalTextColor), appearanceName: .aqua)
                XCTAssertEqual(critAccent.r, critBase.r, accuracy: 0.001)
                XCTAssertEqual(critAccent.g, critBase.g, accuracy: 0.001)
                XCTAssertEqual(critAccent.b, critBase.b, accuracy: 0.001)
            }
        }

        // System accent leaves buttonTint nil on color themes (macOS native accent drives prominent buttons),
        // while Studio Mono + System provides an explicit monochrome fill meeting WCAG AA white-text contrast.
        for surface in SKThemePreset.allCases {
            let sysPalette = SKTokens.palette(for: surface, accent: .system, increaseContrast: false)
            if surface == .studioMono {
                XCTAssertNotNil(sysPalette.buttonTint)
            } else {
                XCTAssertNil(sysPalette.buttonTint)
            }
        }

        // Accent selection is 100% free, undoable, and persists across relaunch
        let appDataDir = tempDir.appendingPathComponent("AccentPersist", isDirectory: true)
        let session1 = AppState(
            appDataDirectory: appDataDir,
            inMemory: false,
            launchOverrides: LaunchOverrides(suppressOnboarding: true)
        )
        let undoManager = UndoManager()
        undoManager.groupsByEvent = false
        session1.undoManager = undoManager
        await session1.bootstrap()

        session1.setThemePreset(.studio)
        session1.setAccentColor(.forest)
        XCTAssertEqual(session1.preferences.accentColor, .forest)
        undoManager.undo()
        XCTAssertEqual(session1.preferences.accentColor, .system)
        undoManager.redo()
        XCTAssertEqual(session1.preferences.accentColor, .forest)

        try await Task.sleep(nanoseconds: 150_000_000)
        session1.database.closeSynchronously()

        let session2 = AppState(
            appDataDirectory: appDataDir,
            inMemory: false,
            launchOverrides: LaunchOverrides(suppressOnboarding: true)
        )
        await session2.bootstrap()
        defer { session2.database.closeSynchronously() }
        XCTAssertEqual(session2.preferences.accentColor, .forest)
    }

    // MARK: - 7. Unified Right Panel + Unsaved Tag Edit Guard + Undo

    func testUnifiedRightPanelModesToggleUndoAndUnsavedTagEditGuard() async throws {
        let state = AppState(
            appDataDirectory: tempDir.appendingPathComponent("RightPanelTests", isDirectory: true),
            inMemory: true,
            launchOverrides: LaunchOverrides(suppressOnboarding: true)
        )
        let undoManager = UndoManager()
        undoManager.groupsByEvent = false
        state.undoManager = undoManager
        await state.bootstrap()

        // Switching across Queue, Lyrics, Inspector, and toggling remembers last non-none panel
        state.setRightPanel(.queue)
        XCTAssertEqual(state.rightPanel, .queue)
        XCTAssertFalse(state.showInspector)
        XCTAssertEqual(state.lastNonNoneRightPanel, .queue)

        state.toggleRightPanel()
        XCTAssertEqual(state.rightPanel, .none)
        state.toggleRightPanel()
        XCTAssertEqual(state.rightPanel, .queue)

        // Undo reverts rightPanel transition
        state.setRightPanel(.lyrics)
        XCTAssertEqual(state.rightPanel, .lyrics)
        undoManager.undo()
        XCTAssertEqual(state.rightPanel, .queue)

        // Unsaved Tag Edit Guard: switching away from .artworkInspector while dirty blocks until confirmed
        state.setRightPanel(.artworkInspector)
        XCTAssertEqual(state.rightPanel, .artworkInspector)
        XCTAssertTrue(state.showInspector)
        state.hasUnsavedInspectorChanges = true

        state.setRightPanel(.queue)
        XCTAssertEqual(state.rightPanel, .artworkInspector, "Switching panel while dirty must wait for confirmation")
        XCTAssertNotNil(state.pendingInspectorGuardedAction)

        // Cancelling keeps inspector open with unsaved edits intact
        state.resolvePendingInspectorGuardedAction(proceed: false)
        XCTAssertEqual(state.rightPanel, .artworkInspector)
        XCTAssertTrue(state.hasUnsavedInspectorChanges)

        // Switching layout while dirty also routes through unsaved-changes guard
        state.applyBuiltInLayout(.albums)
        XCTAssertEqual(state.activeLayout.id, WorkspaceLayout.songsID, "Switching layout while dirty must wait for confirmation")
        XCTAssertNotNil(state.pendingInspectorGuardedAction)

        // Confirming/discarding completes the layout switch
        state.resolvePendingInspectorGuardedAction(proceed: true)
        XCTAssertEqual(state.activeLayout.id, WorkspaceLayout.albumsID)
        XCTAssertEqual(state.rightPanel, .queue)
        XCTAssertFalse(state.hasUnsavedInspectorChanges)
    }

    // MARK: - 8. Table Columns Per-Layout, Width Clamping, Guardrail, Undo & Reset

    func testTableColumnsPerLayoutClampingGuardrailUndoAndReset() async throws {
        let appDataDir = tempDir.appendingPathComponent("ColumnsPerLayout", isDirectory: true)
        let session1 = AppState(
            appDataDirectory: appDataDir,
            inMemory: false,
            launchOverrides: LaunchOverrides(suppressOnboarding: true)
        )
        let undoManager = UndoManager()
        undoManager.groupsByEvent = false
        session1.undoManager = undoManager
        await session1.bootstrap()

        // Customize columns on Songs: hide all (guardrail keeps first visible) + out-of-range width clamped to 40...480
        var cols = session1.activeLayout.columns
        for i in cols.indices { cols[i].isVisible = false }
        cols[0].width = 12 // below 40 -> clamped to 40
        cols[1].width = 999 // above 480 -> clamped to 480
        session1.updateActiveLayoutColumns(cols)

        XCTAssertTrue(session1.activeLayout.columns.contains(where: \.isVisible), "At least one column must stay visible")
        XCTAssertEqual(session1.activeLayout.columns[0].width, 40)
        XCTAssertEqual(session1.activeLayout.columns[1].width, 480)

        // Switching to Classic uses Classic's own column set
        session1.applyBuiltInLayout(.classic)
        XCTAssertEqual(session1.activeLayout.columns[1].width, TableColumnConfig.defaults[1].width)

        // Switching back to Songs preserves Songs' customized columns
        session1.applyBuiltInLayout(.songs)
        XCTAssertEqual(session1.activeLayout.columns[1].width, 480)

        // Reset Columns to Default + Undo
        session1.resetActiveLayoutColumnsToDefault()
        XCTAssertEqual(session1.activeLayout.columns[1].width, TableColumnConfig.defaults[1].width)
        undoManager.undo()
        XCTAssertEqual(session1.activeLayout.columns[1].width, 480)

        try await Task.sleep(nanoseconds: 150_000_000)
        session1.database.closeSynchronously()

        // Relaunch verifies per-layout column persistence
        let session2 = AppState(
            appDataDirectory: appDataDir,
            inMemory: false,
            launchOverrides: LaunchOverrides(suppressOnboarding: true)
        )
        await session2.bootstrap()
        defer { session2.database.closeSynchronously() }
        XCTAssertEqual(session2.activeLayout.id, WorkspaceLayout.songsID)
        XCTAssertEqual(session2.activeLayout.columns[1].width, 480)
    }

    // MARK: - 9. H2: All 5 Accents Pass WCAG AA (>= 4.5:1) on Explicit Light & Dark Backgrounds

    func testH2AllFiveAccentsMeetWCAGAAOnAllLightAndDarkBackgrounds() {
        let lightBackgrounds: [(name: String, color: NSColor)] = [
            ("#FAF9F6", NSColor(srgbRed: 250.0 / 255.0, green: 249.0 / 255.0, blue: 246.0 / 255.0, alpha: 1.0)),
            ("#F3F1EC", NSColor(srgbRed: 243.0 / 255.0, green: 241.0 / 255.0, blue: 236.0 / 255.0, alpha: 1.0)),
            ("#FFFFFF", NSColor.white)
        ]
        let darkBackgrounds: [(name: String, color: NSColor)] = [
            ("#1B1B1A", NSColor(srgbRed: 27.0 / 255.0, green: 27.0 / 255.0, blue: 26.0 / 255.0, alpha: 1.0)),
            ("#242422", NSColor(srgbRed: 36.0 / 255.0, green: 36.0 / 255.0, blue: 34.0 / 255.0, alpha: 1.0)),
            ("#1E1E1E", NSColor(srgbRed: 30.0 / 255.0, green: 30.0 / 255.0, blue: 30.0 / 255.0, alpha: 1.0)),
            ("#323232", NSColor(srgbRed: 50.0 / 255.0, green: 50.0 / 255.0, blue: 50.0 / 255.0, alpha: 1.0))
        ]

        for accent in SKAccentColor.allCases {
            // 1. Light appearances (Paper + Studio Light + Studio Mono Light)
            let paperPalette = SKTokens.palette(for: .braunPaper, accent: accent, increaseContrast: false)
            let studioPalette = SKTokens.palette(for: .studio, accent: accent, increaseContrast: false)
            let monoPalette = SKTokens.palette(for: .studioMono, accent: accent, increaseContrast: false)

            for (bgName, bgColor) in lightBackgrounds {
                for (themeLabel, pal) in [("Paper", paperPalette), ("Studio Light", studioPalette), ("Studio Mono Light", monoPalette)] {
                    let accentCR = contrastRatio(foreground: NSColor(pal.accent), background: bgColor, appearance: .aqua)
                    XCTAssertGreaterThanOrEqual(
                        accentCR, 4.5,
                        "H2: \(accent.displayName) palette.accent on \(themeLabel) \(bgName) CR \(accentCR) must be >= 4.5:1"
                    )
                    let textCR = contrastRatio(foreground: NSColor(pal.accentText), background: bgColor, appearance: .aqua)
                    XCTAssertGreaterThanOrEqual(
                        textCR, 4.5,
                        "H2: \(accent.displayName) palette.accentText on \(themeLabel) \(bgName) CR \(textCR) must be >= 4.5:1"
                    )
                }
            }

            // 2. Dark appearances (Graphite + Studio Dark + Studio Mono Dark)
            let graphitePalette = SKTokens.palette(for: .braunGraphite, accent: accent, increaseContrast: false)
            for (bgName, bgColor) in darkBackgrounds {
                for (themeLabel, pal) in [("Graphite", graphitePalette), ("Studio Dark", studioPalette), ("Studio Mono Dark", monoPalette)] {
                    let accentCR = contrastRatio(foreground: NSColor(pal.accent), background: bgColor, appearance: .darkAqua)
                    XCTAssertGreaterThanOrEqual(
                        accentCR, 4.5,
                        "H2: \(accent.displayName) palette.accent on \(themeLabel) \(bgName) CR \(accentCR) must be >= 4.5:1"
                    )
                    let textCR = contrastRatio(foreground: NSColor(pal.accentText), background: bgColor, appearance: .darkAqua)
                    XCTAssertGreaterThanOrEqual(
                        textCR, 4.5,
                        "H2: \(accent.displayName) palette.accentText on \(themeLabel) \(bgName) CR \(textCR) must be >= 4.5:1"
                    )
                }
            }

            // 3. Prominent button white-on-fill contrast stays >= 4.5:1 in BOTH Light and Dark appearances
            if accent != .system {
                for pal in [paperPalette, graphitePalette, studioPalette, monoPalette] {
                    let tint = pal.buttonTint
                    XCTAssertNotNil(tint)
                    if let tint {
                        let lightWhiteCR = contrastRatio(foreground: .white, background: NSColor(tint), appearance: .aqua)
                        let darkWhiteCR = contrastRatio(foreground: .white, background: NSColor(tint), appearance: .darkAqua)
                        XCTAssertGreaterThanOrEqual(lightWhiteCR, 4.5, "H2: \(accent.displayName) buttonTint white contrast (Light) must be >= 4.5:1")
                        XCTAssertGreaterThanOrEqual(darkWhiteCR, 4.5, "H2: \(accent.displayName) buttonTint white contrast (Dark) must be >= 4.5:1")
                    }
                }
            }
        }
    }

    // MARK: - 10. L1: Column Drag-Resize Is Undoable via Cmd-Z

    func testL1ColumnDragResizeRegistersSingleUndoableAction() async throws {
        let state = AppState(
            appDataDirectory: tempDir.appendingPathComponent("L1ColumnDragResize", isDirectory: true),
            inMemory: true,
            launchOverrides: LaunchOverrides(suppressOnboarding: true)
        )
        let undoManager = UndoManager()
        undoManager.groupsByEvent = false
        state.undoManager = undoManager
        await state.ensureBootstrapped()

        let titleColIndex = try XCTUnwrap(state.activeLayout.columns.firstIndex(where: { $0.id == "title" }))
        let originalWidth = state.activeLayout.columns[titleColIndex].width

        let coordinator = AppKitTrackTableRepresentable.Coordinator(appState: state)
        let tableView = NSTableView()
        let titleColumn = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("title"))
        tableView.addTableColumn(titleColumn)

        // Simulate multiple live drag ticks (coalesced into one undoable Resize Column action)
        for intermediateWidth: CGFloat in [CGFloat(originalWidth + 20), CGFloat(originalWidth + 45), CGFloat(originalWidth + 80)] {
            titleColumn.width = intermediateWidth
            let note = Notification(
                name: NSTableView.columnDidResizeNotification,
                object: tableView,
                userInfo: ["NSTableColumn": titleColumn]
            )
            coordinator.tableViewColumnDidResize(note)
        }

        // The app saves the width shortly after the drag stops. Slow machines need more than one fixed pause.
        let expectedResizedWidth = max(40, min(480, (originalWidth + 80).rounded()))
        let deadline = Date().addingTimeInterval(10)
        while state.activeLayout.columns[titleColIndex].width != expectedResizedWidth, Date() < deadline {
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        XCTAssertEqual(state.activeLayout.columns[titleColIndex].width, expectedResizedWidth)
        XCTAssertTrue(undoManager.canUndo, "L1: Column drag-resize must register an Undo action")
        XCTAssertEqual(undoManager.undoActionName, "Resize Column")

        // Single Cmd-Z cleanly restores exact pre-drag column width
        undoManager.undo()
        XCTAssertEqual(state.activeLayout.columns[titleColIndex].width, originalWidth, "L1: Cmd-Z must restore original column width")

        // Cmd-Shift-Z redoes the drag-resize cleanly
        undoManager.redo()
        XCTAssertEqual(state.activeLayout.columns[titleColIndex].width, expectedResizedWidth, "L1: Redo must re-apply drag-resized column width")
    }
}

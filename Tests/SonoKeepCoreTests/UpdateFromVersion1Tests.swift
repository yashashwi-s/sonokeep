import Foundation
import SQLite3
import XCTest
@testable import SonoKeepCore

/// A library made by version 1.0 is opened by this one. Nothing in it may get lost.
final class UpdateFromVersion1Tests: XCTestCase {
    private var folder: URL!
    private var library: URL { folder.appendingPathComponent("library.sqlite") }

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("SonoKeepUpdate-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try run(LibraryOfVersion1.sql, on: library)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: folder)
    }

    func testEveryRowOfVersion1IsStillThere() async throws {
        let before = try rows(of: library)
        XCTAssertGreaterThan(before.count, 70)
        try await LibraryDatabase(url: library).close()
        let after = try rows(of: library)

        // What the new version means to change. Everything else has to be the same in every column.
        let changed: Set<String> = [
            // Filed under the artist without guests, and the compilation under "Various Artists".
            "tracks \(id(12)) album_artist_display", "tracks \(id(12)) effective_sort_album_artist",
            "tracks \(id(14)) album_artist_display", "tracks \(id(14)) effective_sort_album_artist",
            // The built-in layouts have new names, the old ones that were changed or in use become the user's own.
            "saved_layouts 00000000-0000-0000-0000-000000000201 name", "saved_layouts 00000000-0000-0000-0000-000000000204 name",
            "saved_layouts 00000000-0000-0000-0000-000000000202 is_built_in",
        ]
        // Read below in their new form, counted anew, or the time of the change.
        let rewritten = [" layout_json", " value_json", "app_preferences app_preferences updated_at"]
        // Analyzed again on another scale, and a built-in layout nobody had changed or used.
        let gone: Set<String> = ["sonic_features \(id(10))", "saved_layouts 00000000-0000-0000-0000-000000000203"]
        for (row, columns) in before where !gone.contains(row) && !row.hasPrefix("library_stats") {
            guard let now = after[row] else { XCTFail("lost: \(row)"); continue }
            for (column, value) in columns where now[column] != value {
                let name = "\(row) \(column)"
                guard !changed.contains(name), !rewritten.contains(where: name.hasSuffix) else { continue }
                XCTFail("\(name): \(value) became \(now[column] ?? "nothing")")
            }
        }

        // The next start changes nothing more.
        try await LibraryDatabase(url: library).close()
        XCTAssertEqual(try rows(of: library), after)
    }

    func testTheNewVersionReadsWhatVersion1Wrote() async throws {
        let database = try LibraryDatabase(url: library)
        let sources = try await database.fetchSources()
        let usb = try XCTUnwrap(sources.first { $0.id == id(1) })
        XCTAssertEqual(sources.count, 2)
        XCTAssertEqual(usb.bookmarkData, Data([1, 2, 0, 255]))
        XCTAssertEqual(usb.managementMode, .managed)
        XCTAssertEqual(usb.filter, SourceFilter(
            includePatterns: ["*.flac"], excludePatterns: [], allowedFormats: [.flac], minBitrateKbps: 128, ignoreHiddenFiles: false, followSymlinks: true
        ))

        let songs = try await database.fetchAllTracks()
        let first = try await database.fetchTrack(id: id(10))
        XCTAssertEqual(songs.count, 6)
        XCTAssertEqual(first?.title, "夜に駆ける")
        XCTAssertEqual(first?.albumArtists, ["Одна", "أغنية"])
        XCTAssertEqual(first?.customFields, ["MY KEY": ["a", "b"], "ключ": [""]])
        XCTAssertEqual(first?.rating, 90)
        XCTAssertEqual(first?.playCount, 41)
        XCTAssertEqual(first?.isLoved, true)
        XCTAssertEqual(first?.resumePositionSeconds, 33.25)
        // The edit that was only made in the library keeps standing against the file. Taken back or written edits do not.
        let edited = try await database.fetchTrack(id: id(13))
        XCTAssertEqual(edited?.title, "Two!")
        XCTAssertEqual(edited?.userEditedFields.contains("title"), true)
        XCTAssertEqual(songs.filter { !$0.userEditedFields.isEmpty }.map(\.id), [id(13)])
        XCTAssertEqual(Set(songs.filter(\.hasLegacyMetadataGuard).map(\.id)), [id(12), id(13)])

        let folders = try await database.fetchPlaylistFolders()
        XCTAssertEqual(folders.first { $0.id == id(21) }?.parentFolderID, id(20))
        let playlists = try await database.fetchManualPlaylists()
        let mine = playlists.first { $0.id == id(22) }
        XCTAssertEqual(playlists.count, 2)
        XCTAssertEqual(mine?.trackIDs, [id(13), id(10), id(10), id(99), id(12)])
        XCTAssertEqual(mine?.folderID, id(21))
        let smart = try await database.fetchSmartPlaylists()
        XCTAssertEqual(smart.first?.rootGroup.children.count, 2)
        XCTAssertEqual(smart.first?.limit, SmartPlaylistLimit(amount: 25, unit: .gigabytes))
        let edits = try await database.fetchTagTransactions(limit: 10)
        XCTAssertEqual(edits.flatMap(\.snapshots).count, 3)
        let queue = try await database.fetchScrobbleQueue()
        XCTAssertEqual(queue.first?.lastError, "offline")
        let steps = try await database.fetchTagActionGroups().first { $0.id == id(31) }?.steps
        XCTAssertEqual(steps?.first?.kind, .regexReplace)
        let tags = try await database.fetchVirtualTags()
        XCTAssertEqual(tags.first { $0.id == id(30) }?.expression, "if(year > 0, \"夜\", title)")
        let byTitle = try await database.searchTracks(query: "駆ける")
        XCTAssertEqual(byTitle.map(\.id), [id(10)])

        let layouts = try await database.fetchSavedLayouts()
        let own = layouts.first { $0.id == id(60) }
        XCTAssertEqual(own?.name, "Mein Layout")
        XCTAssertEqual(own?.rightPanel, .artworkInspector)
        XCTAssertEqual(own?.primaryDestination, .artists)
        XCTAssertEqual(own?.sortColumnID, "rating")
        XCTAssertEqual(own?.columnBrowserPanes, [.decade, .hiRes])
        XCTAssertEqual(layouts.first { $0.id == WorkspaceLayout.songsID }?.columns.map(\.width), [312, 91])
        XCTAssertEqual(layouts.first { $0.id == WorkspaceLayout.legacyClassicalCollectorID }?.isBuiltIn, false)

        let settings = try await database.fetchPreferences()
        check(settings)
        XCTAssertEqual(settings.themePreset, .braunGraphite)
        XCTAssertEqual(settings.perDeviceAudioSettings["DAC"]?.crossfeedOverride, .cmoy)
        XCTAssertEqual(settings.perDeviceAudioSettings["DAC"]?.maxSampleRateHz, 192_000)
        await database.close()
    }

    /// Some taggers leave a zero byte between two artists. SQLite ends the text there, so "a", zero, "b" and "a" were one and the
    /// same name to it. Counting the artists failed, and with it the whole library did not open any more.
    func testANameWithAZeroByteDoesNotKeepTheLibraryClosed() async throws {
        try run("""
        UPDATE tracks SET artists_json = '["a\\u0000b"]', genres_json = '["\\u0000", "Jazz\\u0000Rock"]' WHERE id = '\(id(12))';
        UPDATE tracks SET album = 'Live', artists_json = '["a"]', genres_json = '["Jazz"]' WHERE id = '\(id(13))';
        """, on: library)
        let database = try LibraryDatabase(url: library)
        let opened = try await database.fetchLibraryStats()
        let songs = try await database.fetchAllTracks()
        let twins = songs.filter { [id(12), id(13)].contains($0.id) }
        XCTAssertEqual(Set(twins.flatMap(\.artists)), ["a\0b", "a"])

        // Counted along with each change and counted anew it has to be the same, down to the last song.
        try await database.deleteTracks(ids: [id(12)])
        var counted = try await database.fetchLibraryStats()
        var anew = try await database.rebuildLibraryStats()
        XCTAssertEqual(counted, anew)
        XCTAssertEqual(counted.totalArtists, opened.totalArtists)
        try await database.upsertTracks(twins)
        counted = try await database.fetchLibraryStats()
        anew = try await database.rebuildLibraryStats()
        XCTAssertEqual(counted, anew)
        XCTAssertEqual(counted.totalArtists, opened.totalArtists)
        XCTAssertEqual(counted.totalGenres, opened.totalGenres)
        try await database.deleteTracks(ids: songs.map(\.id))
        counted = try await database.fetchLibraryStats()
        anew = try await database.rebuildLibraryStats()
        XCTAssertEqual(counted, anew)
        XCTAssertEqual(counted.totalArtists, 0)
        await database.close()
    }

    /// The first start after the update shows a small window while it works. Later starts and new libraries do not need it.
    func testOnlyTheFirstOpeningNeedsPreparation() async throws {
        XCTAssertTrue(LibraryDatabase.needsPreparation(at: library))
        try await LibraryDatabase(url: library).close()
        XCTAssertFalse(LibraryDatabase.needsPreparation(at: library))
        XCTAssertFalse(LibraryDatabase.needsPreparation(at: folder.appendingPathComponent("none.sqlite")))

        // After an update of the system the order of the names has to be looked at again.
        try run("PRAGMA user_version = 1;", on: library)
        XCTAssertTrue(LibraryDatabase.needsPreparation(at: library))
        try await LibraryDatabase(url: library).close()
        XCTAssertFalse(LibraryDatabase.needsPreparation(at: library))
    }

    /// One setting that this version can't read used to cost all the others in the update.
    func testOneUnreadableSettingCostsNoOther() async throws {
        try run("UPDATE app_preferences SET value_json = replace(value_json, 'braunGraphite', 'gone');", on: library)
        let database = try LibraryDatabase(url: library)
        let settings = try await database.fetchPreferences()
        XCTAssertEqual(settings.themePreset, .studio)
        check(settings)
        let guarded = try await database.fetchAllTracks().filter(\.hasLegacyMetadataGuard).map(\.id)
        XCTAssertEqual(Set(guarded), [id(12), id(13)])
        await database.close()
    }

    private func check(_ settings: AppPreferences, line: UInt = #line) {
        XCTAssertEqual(settings.tagWritePolicy, .canWriteTags, line: line)
        XCTAssertEqual(settings.crossfadeSeconds, 4.5, line: line)
        XCTAssertEqual(settings.selectedEQPresetID, "my-preset", line: line)
        XCTAssertTrue(settings.eqEnabled, line: line)
        XCTAssertEqual(settings.autoEQRouting.manualFallbackPresetID, "my-preset", line: line)
        XCTAssertTrue(settings.autoEQRouting.manualFallbackEQEnabled, line: line)
        XCTAssertEqual(settings.activeHeadphoneProfileID, "hd600", line: line)
        XCTAssertEqual(settings.crossfeedPreset, .jmeier, line: line)
        XCTAssertEqual(settings.lastFMUsername, "u", line: line)
        XCTAssertEqual(settings.autoBackupIntervalHours, 7, line: line)
        XCTAssertEqual(settings.activeLayoutID, id(60), line: line)
        XCTAssertEqual(settings.textSize, .extraLarge, line: line)
        XCTAssertEqual(settings.inboxWatchFolders, ["/Inbox"], line: line)
        XCTAssertEqual(settings.organizationRuleTemplate, "{title}", line: line)
        XCTAssertTrue(settings.hasChosenStartingView, line: line)
        XCTAssertTrue(settings.hasAnsweredFirstTagEditPrompt, line: line)
    }

    /// One value nobody can read brought back every shortcut the user had taken away, also those that work in all apps.
    func testShortcutsThatWereTakenAwayStayAwayBesideADamagedSetting() throws {
        var settings = AppPreferences()
        settings.shortcutAssignments["playPause"] = ShortcutAssignment(combo: nil, scope: .global)
        settings.shortcutAssignments["nextTrack"] = ShortcutAssignment(combo: ShortcutKeyCombo(keyCode: 40, modifierBits: ShortcutKeyCombo.commandBit), scope: .app)
        var stored = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(settings)) as? [String: Any])
        func read() throws -> AppPreferences {
            LibraryDatabase.decodePreferencesResiliently(from: try JSONSerialization.data(withJSONObject: stored))
        }
        stored["textSize"] = "gigantic"
        XCTAssertEqual(try read().shortcutAssignments, settings.shortcutAssignments)

        // A shortcut that can't be read is lost alone.
        var shortcuts = try XCTUnwrap(stored["shortcutAssignments"] as? [String: Any])
        shortcuts["previousTrack"] = "nonsense"
        stored["shortcutAssignments"] = shortcuts
        settings.shortcutAssignments["previousTrack"] = nil
        XCTAssertEqual(try read().shortcutAssignments, settings.shortcutAssignments)
        stored["shortcutAssignments"] = [1]
        XCTAssertEqual(try read().shortcutAssignments, AppPreferences().shortcutAssignments)
    }

    /// The app can end while it copies the library before the update. Such copies are as large as the library and hidden.
    func testCopiesOfAnEarlierAttemptGiveWay() async throws {
        let old = LibraryDatabase.preMigrationBackupURL(for: library, targetVersion: LibraryDatabase.currentSchemaVersion)
        try Data("half".utf8).write(to: old)
        let hidden = [".library.pre-v8-backup.sqlite.tmp-1", ".library.pre-v8-backup.sqlite.tmp-1-journal", ".library.pre-v5-backup.sqlite.tmp-2"]
        func leaveCopies(in hours: Double) throws {
            for name in hidden {
                let file = folder.appendingPathComponent(name)
                try Data(count: 100).write(to: file)
                try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: hours * 3_600)], ofItemAtPath: file.path)
            }
        }
        func names() throws -> Set<String> { Set(try FileManager.default.contentsOfDirectory(atPath: folder.path)) }

        // One that changed a moment ago can belong to a copy that is being made right now.
        try leaveCopies(in: 0)
        try await LibraryDatabase(url: library).close()
        XCTAssertTrue(try names().isSuperset(of: hidden))
        for version in [5, LibraryDatabase.currentSchemaVersion] {
            let backup = try rows(of: LibraryDatabase.preMigrationBackupURL(for: library, targetVersion: version))
            XCTAssertEqual(backup.keys.filter { $0.hasPrefix("tracks ") }.count, 6)
            XCTAssertNotNil(backup["schema_version 4"])
            XCTAssertNil(backup["schema_version 8"])
        }

        try leaveCopies(in: -2)
        try Data(count: 100).write(to: folder.appendingPathComponent(".other.pre-v8-backup.sqlite.tmp-3"))
        try await LibraryDatabase(url: library).close()
        XCTAssertEqual(try names().filter { $0.contains(".tmp-") }, [".other.pre-v8-backup.sqlite.tmp-3"])
    }

    /// A damaged library is not converted, not changed, and called what it is.
    func testADamagedLibraryIsLeftAsItIs() throws {
        var bytes = try Data(contentsOf: library)
        let size = 4_096
        for page in stride(from: 8, to: bytes.count / size, by: 3) {
            bytes.replaceSubrange((page * size)..<(page * size + 200), with: Data(repeating: 0xA5, count: 200))
        }
        try bytes.write(to: library)
        XCTAssertThrowsError(try LibraryDatabase(url: library)) { error in
            XCTAssertTrue(error is LibraryFileDamagedError || error.plainText == String(localized: "The library database couldn't be read."), "\(error)")
        }
        // The first two pages hold the way the file is written, which opening it changes.
        XCTAssertEqual(try Data(contentsOf: library).dropFirst(2 * size), bytes.dropFirst(2 * size))
    }

    /// SQLite's words for a damaged file have "disk" in them.
    func testADamagedFileIsNotCalledAFullDisk() {
        let damaged = SonoKeepError.databaseError("database disk image is malformed").plainText
        XCTAssertEqual(damaged, String(localized: "The library database couldn't be read."))
        XCTAssertNotEqual(SonoKeepError.databaseError("database or disk is full").plainText, damaged)
    }

    /// Version 1.0 had one size of the album covers for the whole app, now each layout has its own.
    func testTheSizeOfTheAlbumCoversIsTakenOver() throws {
        for layout in WorkspaceLayout.builtIns {
            let next = layout.takingAlbumCoverSize(208)
            if layout.builtInKind == .nowPlaying {
                XCTAssertEqual(next, layout)
                continue
            }
            XCTAssertEqual(next.effectiveStudioExtensions.albumCoverZoomPoints, 208)
            XCTAssertEqual(next.effectiveStudioExtensions.viewMode, layout.effectiveStudioExtensions.viewMode)
            XCTAssertEqual(next.rightPanel, layout.rightPanel)
            XCTAssertEqual(next.takingAlbumCoverSize(128), next)
            XCTAssertEqual(layout.takingAlbumCoverSize(160), layout)
        }
    }

    /// Version 1.0 had one list of songs for Classic, Browser and Gallery. Whoever used Classic or Gallery last starts there again.
    func testTheColumnsAreTheSameInEveryBuiltInLayout() async throws {
        let sql = """
        UPDATE app_preferences SET value_json = json_set(value_json, '$.activeLayoutPreset', 'classic', '$.activeLayoutID', '\(WorkspaceLayout.songsID.uuidString)');
        UPDATE saved_layouts SET layout_json = json_set(layout_json, '$.columnBrowserPanes', json('["composer","album"]'), '$.groupByField', 'genre')
            WHERE id = '\(WorkspaceLayout.songsID.uuidString)';
        """
        try run(sql, on: library)
        let database = try LibraryDatabase(url: library)
        let settings = try await database.fetchPreferences(), layouts = try await database.fetchSavedLayouts()
        XCTAssertEqual(settings.activeLayoutID, WorkspaceLayout.classicID)
        for id in [WorkspaceLayout.classicID, WorkspaceLayout.songsID, WorkspaceLayout.albumsID] {
            let layout = try XCTUnwrap(layouts.first { $0.id == id })
            XCTAssertEqual(layout.columns.map(\.width), [312, 91], layout.name)
            XCTAssertEqual(layout.columnBrowserPanes, [.composer, .album], layout.name)
            XCTAssertEqual(layout.groupByField, "genre", layout.name)
            XCTAssertEqual(layout.sortColumnID, "year", layout.name)
        }
        // A layout with columns of its own keeps them.
        XCTAssertEqual(layouts.first { $0.id == id(60) }?.columns.map(\.id), ["rating"])
        await database.close()
    }

    func testAlbumsKeepsAGroupingAndSortingOfItsOwn() async throws {
        try run("""
        UPDATE saved_layouts SET layout_json = json_set(layout_json, '$.groupByField', 'genre', '$.sortColumnID', 'year', '$.sortAscending', json('false'))
            WHERE id = '\(WorkspaceLayout.albumsID.uuidString)';
        UPDATE saved_layouts SET layout_json = json_set(layout_json, '$.groupByField', 'artist', '$.sortColumnID', 'title')
            WHERE id = '\(WorkspaceLayout.songsID.uuidString)';
        """, on: library)
        let database = try LibraryDatabase(url: library)
        let layouts = try await database.fetchSavedLayouts()
        let albums = try XCTUnwrap(layouts.first { $0.id == WorkspaceLayout.albumsID })
        XCTAssertEqual(albums.groupByField, "genre")
        XCTAssertEqual(albums.sortColumnID, "year")
        XCTAssertFalse(albums.sortAscending)
        await database.close()
    }

    // MARK: - Opening whatever the rows hold

    /// An index, the search and the totals are made from the songs. Version 1.0 opened a library with damage in one of them every day, the
    /// update called it damaged and an empty library was shown.
    func testDamageOutsideOfTheRowsOfTheUserCostsNothing() async throws {
        try await LibraryDatabase(url: library).close()
        // A song is counted again when its library was made anew, and these say when.
        func own(_ url: URL) throws -> [String: [String: String]] {
            try rows(of: url).filter { !["library_stats", "credit_", "schema_version", "app_preferences", "saved_layouts"].contains(where: $0.key.hasPrefix) }
        }
        let expected = try own(library)
        XCTAssertGreaterThan(expected.count, 60)

        for damaged in ["idx_tracks_sort_album_artist", "idx_tracks_file_path", "idx_play_history_track", "tracks_fts_data", "library_stats_distinct"] {
            let file = folder.appendingPathComponent("\(damaged)/library.sqlite")
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try run(LibraryOfVersion1.sql, on: file)
            try fillFirstPage(of: damaged, in: file)
            let before = try Data(contentsOf: file)

            let database = try LibraryDatabase(url: file)
            XCTAssertEqual(try own(file), expected, damaged)
            let settings = try await database.fetchPreferences(), found = try await database.searchTracks(query: "駆ける")
            check(settings)
            XCTAssertEqual(found.map(\.id), [id(10)], damaged)
            let counted = try await database.fetchLibraryStats(), anew = try await database.rebuildLibraryStats()
            XCTAssertEqual(counted, anew, damaged)
            XCTAssertEqual(counted.totalTracks, 6, damaged)
            // Everything can be changed again.
            for var song in try await database.fetchAllTracks() {
                song.title = "New"
                song.albumArtists = ["New"]
                try await database.upsertTrack(song)
            }
            try await database.deleteTracks(ids: [id(10), id(12)])
            await database.close()
            XCTAssertTrue(LibraryDatabase.isIntactLibrary(at: file), damaged)
            // The next start finds nothing to do, and the old file is still there.
            try await LibraryDatabase(url: file).close()
            let kept = LibraryDatabase.preMigrationBackupURL(for: file, targetVersion: LibraryDatabase.currentSchemaVersion)
            XCTAssertEqual(try Data(contentsOf: kept).count, before.count, damaged)
            let names = try FileManager.default.contentsOfDirectory(atPath: file.deletingLastPathComponent().path)
            XCTAssertEqual(names.filter { $0.contains(".tmp-") }, [], damaged)
        }
    }

    /// Another connection would go on in the file that was replaced. And no old file that was kept gives way to a later one.
    func testTheNewFileWaitsUntilNobodyElseHasTheLibraryOpen() async throws {
        let other = try LibraryDatabase(url: library)
        try await other.upsertTrack(Track(filePath: "/newest.mp3", title: "Newest"))
        XCTAssertFalse(LibraryDatabase.carryOver(library, began: Date()))
        try await other.upsertTrack(Track(filePath: "/later.mp3", title: "Later"))
        await other.close()
        func kept() throws -> [String] {
            try FileManager.default.contentsOfDirectory(atPath: folder.path).filter { $0.contains("before-repair") || $0.contains(".tmp-") }.sorted()
        }
        XCTAssertEqual(try kept(), [])

        XCTAssertTrue(LibraryDatabase.carryOver(library, began: Date()))
        let first = try Data(contentsOf: folder.appendingPathComponent("library.before-repair.sqlite"))
        XCTAssertTrue(LibraryDatabase.carryOver(library, began: Date()))
        XCTAssertEqual(try kept(), ["library.before-repair-2.sqlite", "library.before-repair.sqlite"])
        XCTAssertEqual(try Data(contentsOf: folder.appendingPathComponent("library.before-repair.sqlite")), first)
        let database = try LibraryDatabase(url: library)
        let titles = try await database.fetchAllTracks().map(\.title)
        XCTAssertEqual(titles.count, 8)
        XCTAssertTrue(titles.contains("Newest") && titles.contains("Later"))
        await database.close()
    }

    /// The system can sort "Groß a" before "Große", that before "Grosser", and that before "Groß a". SQLite then does not find a song in
    /// the index and calls the file malformed: the library did not open after the update, and such songs could not be changed or deleted.
    func testNamesTheSystemCannotSortKeepNoLibraryClosed() async throws {
        let words = ["Groß", "Große", "Grosser", "Gross", "Straße", "Strasse", "Weiß", "Weiss", "a", "und", "er", "ﬁn", "fin", "パ", "ハ\u{309A}", "\u{FFFD}", "1"]
        var state: UInt64 = 7
        func name() -> String {
            (0..<3).map { _ in
                state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
                return words[Int(state >> 33) % words.count]
            }.joined(separator: state >> 40 & 1 == 0 ? " " : "")
        }
        var sql = "CREATE TEMP TABLE song AS SELECT * FROM tracks WHERE id = '\(id(12))';"
        for number in 1_000..<1_600 {
            let artist = name(), names = "artist_display = '\(artist) feat. X', artists_json = '[\"\(artist) feat. X\"]', album_artist_display = '\(artist) feat. X'"
            sql += """
            UPDATE song SET id = '\(id(number))', file_path = '/\(number).mp3', is_compilation = 0, album_artists_json = '[]', sort_album_artist = NULL, \(names),
                title = '\(name())', album = '\(name())', effective_sort_title = '\(name())', effective_sort_album = '\(name())',
                effective_sort_artist = '\(artist) feat. X', effective_sort_album_artist = '\(artist) feat. X';
            INSERT INTO tracks SELECT * FROM song;
            """
        }
        try run(sql, on: library)

        let database = try LibraryDatabase(url: library)
        let songs = try await database.fetchAllTracks()
        XCTAssertEqual(songs.count, 606)
        XCTAssertEqual(songs.filter { $0.albumArtistDisplay.contains("feat.") }.map(\.albumArtistDisplay), [])
        for song in songs.prefix(100) {
            var changed = song
            changed.title = name()
            changed.artists = [name()]
            try await database.upsertTrack(changed)
        }
        for song in songs.dropFirst(50).prefix(100) { try await database.deleteTracks(ids: [song.id]) }
        let left = try await database.fetchAllTracks().count
        XCTAssertEqual(left, 506)
        await database.close()
        // A backup of it can be opened too.
        try LibraryDatabase.prepareRestoredLibrary(at: library)
        try await LibraryDatabase(url: library).close()
    }

    /// Foundation ends the app over a broken name in JSON instead of throwing an error.
    func testJSONWithABrokenNameKeepsNoLibraryClosed() async throws {
        for name in [#"\ud800"#, #"\q"#, #"\u00"#, #"a\"#, "a\u{1}b"] {
            let json = "{\"\(name)\":1,\"id\":\"\(id(1).uuidString)\"}"
            XCTAssertThrowsError(try JSONDecoder().decodeStored(Track.self, from: Data(json.utf8)), name)
            let file = folder.appendingPathComponent("\(UUID().uuidString)/library.sqlite")
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try run(LibraryOfVersion1.sql + [
                "app_preferences SET value_json", "saved_layouts SET layout_json", "tag_snapshots SET previous_track_json", "smart_playlists SET definition_json",
                "tag_action_groups SET payload_json", "sources SET filter_json", "tag_transactions SET file_moves_json",
            ].map { "\nUPDATE \($0) = '\(json)';" }.joined(), on: file)
            let database = try LibraryDatabase(url: file)
            let songs = try await database.fetchAllTracks(), sources = try await database.fetchSources()
            XCTAssertEqual(songs.count, 6)
            XCTAssertEqual(sources.count, 2)
            _ = try await database.fetchPreferences()
            _ = try await database.fetchSavedLayouts()
            _ = try await database.fetchSmartPlaylists()
            _ = try await database.fetchTagActionGroups()
            _ = try await database.fetchTagTransactions(limit: 10)
            await database.close()
        }
        for text in [#"{"a\"\\\/\b\u00e9\ud83d\ude00é":[1,"\n"]}"#, "[]", "{\n \"a\" : null }"] {
            XCTAssertTrue(JSONDecoder.hasReadableTexts(Data(text.utf8)), text)
        }
    }

    /// The same for a damaged byte: the album notes are a file of their own, which nothing else has checked.
    func testNotesWithADamagedByteStayAsTheyAre() async throws {
        for bytes in [[0xC9], [0xFF], [0xC0, 0xAF], [0xED, 0xA0, 0x80]] as [[UInt8]] {
            let notes = Data("{\"schemaVersion\":1,\"album".utf8) + Data(bytes) + Data("\":\"Café\",\"notes\":[]}".utf8)
            let file = folder.appendingPathComponent("\(UUID().uuidString).json")
            try notes.write(to: file)
            let store = LocalAlbumNotesStore(storageURL: file)
            _ = await store.exportMarkdown()
            let isUnread = await store.hasUnreadDiskError
            XCTAssertTrue(isUnread)
            XCTAssertEqual(try Data(contentsOf: file), notes)
        }
    }

    /// Adding up the sizes of the files ended the app at every start.
    func testNumbersNobodyCanBelieveKeepNoLibraryClosed() async throws {
        try run("UPDATE tracks SET file_size = 9223372036854775807, play_count = 9223372036854775807, duration_seconds = 9e999, year = -5;", on: library)
        let database = try LibraryDatabase(url: library)
        let songs = try await database.fetchAllTracks()
        XCTAssertEqual(songs.count, 6)
        for var song in songs {
            song.title = "New"
            try await database.upsertTrack(song)
        }
        try await database.deleteTracks(ids: songs.map(\.id))
        let count = try await database.fetchLibraryStats().totalTracks
        XCTAssertEqual(count, 0)
        await database.close()
    }

    // MARK: -

    /// Garbage over the first page of an index or a table.
    private func fillFirstPage(of name: String, in file: URL) throws {
        let handle = try open(file)
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(handle, "SELECT rootpage FROM sqlite_master WHERE name = '\(name)';", -1, &statement, nil) == SQLITE_OK,
              let statement, sqlite3_step(statement) == SQLITE_ROW else { throw SonoKeepError.databaseError(name) }
        let page = LibraryDatabase.columnInt(statement, 0)
        sqlite3_finalize(statement)
        sqlite3_close_v2(handle)
        var bytes = try Data(contentsOf: file)
        bytes.replaceSubrange(((page - 1) * 4_096)..<(page * 4_096), with: Data(repeating: 0xA5, count: 4_096))
        try bytes.write(to: file)
    }

    private func id(_ number: Int) -> UUID {
        UUID(uuidString: "00000000-0000-4000-8000-" + String(format: "%012d", number))!
    }

    private func open(_ url: URL) throws -> OpaquePointer {
        var handle: OpaquePointer?
        guard sqlite3_open(url.path, &handle) == SQLITE_OK, let handle else { throw CocoaError(.fileReadUnknown) }
        try LibraryDatabase.registerMacLocalizedCollation(on: handle)
        return handle
    }

    private func run(_ sql: String, on url: URL) throws {
        let handle = try open(url)
        defer { sqlite3_close_v2(handle) }
        try LibraryDatabase.executeRaw(handle, sql: "BEGIN;\n\(sql)\nCOMMIT;")
    }

    /// Every row of every table except the search index: "table key" and its columns, NULL and types told apart.
    private func rows(of url: URL) throws -> [String: [String: String]] {
        let handle = try open(url)
        defer { sqlite3_close_v2(handle) }
        func each(_ sql: String, _ body: (OpaquePointer) -> Void) throws {
            var statement: OpaquePointer?
            guard sqlite3_prepare_v2(handle, sql, -1, &statement, nil) == SQLITE_OK, let statement else {
                throw SonoKeepError.databaseError(LibraryDatabase.errorMessage(handle))
            }
            defer { sqlite3_finalize(statement) }
            while sqlite3_step(statement) == SQLITE_ROW { body(statement) }
        }
        var tables: [String] = []
        try each("SELECT name FROM sqlite_master WHERE type = 'table' AND name NOT LIKE '%fts%' AND name NOT LIKE 'sqlite_%';") {
            tables.append(LibraryDatabase.columnString($0, 0))
        }
        var result: [String: [String: String]] = [:]
        for table in tables {
            var columns: [String] = []
            var keys: [String] = []
            try each("PRAGMA table_info(\(table));") {
                columns.append(LibraryDatabase.columnString($0, 1))
                if LibraryDatabase.columnInt($0, 5) > 0 { keys.append(LibraryDatabase.columnString($0, 1)) }
            }
            let key = keys.isEmpty ? "rowid" : keys.joined(separator: " || ' ' || ")
            let values = columns.map { "quote(\"\($0)\")" }.joined(separator: ", ")
            try each("SELECT \(key), \(values) FROM \"\(table)\";") { statement in
                var row: [String: String] = [:]
                for (index, column) in columns.enumerated() { row[column] = LibraryDatabase.columnString(statement, Int32(index + 1)) }
                result["\(table) \(LibraryDatabase.columnString(statement, 0))"] = row
            }
        }
        return result
    }
}

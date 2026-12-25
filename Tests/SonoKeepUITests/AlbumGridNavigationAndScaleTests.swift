import AppKit
import Darwin
import Foundation
import SQLite3
import SwiftUI
import XCTest
import SonoKeepTestSupport
@testable import SonoKeepCore
@testable import SonoKeepMetadata
@testable import SonoKeepUI

@MainActor
final class AlbumGridNavigationAndScaleTests: XCTestCase {
    private var tempDir: URL!

    override func setUp() async throws {
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("SonoKeep-AlbumGridNavScale-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        if let tempDir {
            try? FileManager.default.removeItem(at: tempDir)
        }
    }

    // MARK: - Helpers

    private func currentResidentMemoryMB() -> Double {
        var info = mach_task_basic_info()
        var count = mach_msg_type_number_t(MemoryLayout<mach_task_basic_info>.size) / 4
        let kerr: kern_return_t = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: 1) {
                task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), $0, &count)
            }
        }
        guard kerr == KERN_SUCCESS else { return 0 }
        return Double(info.resident_size) / (1024.0 * 1024.0)
    }

    private func makeSolidPNG(width: Int, height: Int, r: UInt8, g: UInt8, b: UInt8) throws -> Data {
        try TestFixtures.makeSolidPNG(width: width, height: height, r: r, g: g, b: b)
    }

    /// High-speed bulk SQLite insert helper for seeding 50,000–200,000 tracks in seconds.
    private func bulkSeedTracks(
        dbURL: URL,
        albumStartIndex: Int,
        albumCount: Int,
        tracksPerAlbum: Int = 10
    ) throws {
        var handle: OpaquePointer?
        guard sqlite3_open_v2(dbURL.path, &handle, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK,
              let h = handle else {
            throw SonoKeepError.databaseError("Unable to open DB for bulk seed")
        }
        defer { sqlite3_close_v2(h) }

        sqlite3_create_collation_v2(h, "MAC_LOCALIZED", SQLITE_UTF8, nil, { _, l1, p1, l2, p2 -> Int32 in
            let minLen = Int(min(l1, l2))
            if minLen > 0, let p1, let p2 {
                let cmp = memcmp(p1, p2, minLen)
                if cmp != 0 { return cmp < 0 ? -1 : 1 }
            }
            if l1 == l2 { return 0 }
            return l1 < l2 ? -1 : 1
        }, nil)

        let sql = """
        INSERT INTO tracks (
            id, file_path, is_offline, file_size, date_added, date_modified, is_corrupt,
            format, tag_types_json, codec_name, sample_rate, bit_depth, channels, bitrate_kbps, duration_seconds,
            is_lossless, is_hires, artwork_hash, artwork_width, artwork_height, has_front_cover, has_back_cover, has_booklet,
            title, artists_json, album, album_artists_json, genres_json, track_number, disc_number, year,
            is_compilation, is_gapless, composers_json, conductors_json, performers_json, moods_json, styles_json, custom_fields_json,
            rating, play_count, skip_count, is_loved,
            artist_display, album_artist_display, genre_display, composer_display,
            effective_sort_title, effective_sort_album, effective_sort_artist, effective_sort_album_artist, effective_sort_composer,
            album_type, user_edited_fields, legacy_metadata_guard
        ) VALUES (
            ?, ?, 0, 25000000, ?, ?, 0,
            ?, '["vorbis"]', ?, ?, ?, 2, ?, ?,
            ?, ?, ?, 600, 600, 1, 0, 0,
            ?, ?, ?, ?, ?, ?, 1, ?,
            0, 0, '[]', '[]', '[]', '[]', '[]', '{}',
            0, 0, 0, 0,
            ?, ?, ?, '',
            ?, ?, ?, ?, '',
            ?, '', 0
        );
        """

        XCTAssertEqual(sqlite3_exec(h, "PRAGMA synchronous = OFF; BEGIN IMMEDIATE;", nil, nil, nil), SQLITE_OK)
        var stmt: OpaquePointer?
        XCTAssertEqual(sqlite3_prepare_v2(h, sql, -1, &stmt, nil), SQLITE_OK)
        let s = try XCTUnwrap(stmt)
        defer { sqlite3_finalize(s) }

        let genres = ["Jazz", "Classical", "Rock", "Electronic", "Ambient", "Folk"]
        let releaseTypes = ["studio", "studio", "studio", "live", "ep", "soundtrack"]
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

        func bindText(_ idx: Int32, _ text: String) {
            sqlite3_bind_text(s, idx, text, -1, transient)
        }

        let baseTimestamp: Double = 1_700_000_000
        for a in albumStartIndex..<(albumStartIndex + albumCount) {
            let artist = String(format: "Artist %04d", a % 2000)
            let album = String(format: "Album %05d", a)
            let year = 1960 + (a % 66)
            let genre = genres[a % genres.count]
            let releaseType = releaseTypes[a % releaseTypes.count]
            let isHiRes = (a % 5 == 0)
            let isLossless = (a % 4 != 3)
            let format = isLossless ? "flac" : "mp3"
            let codec = isLossless ? "FLAC" : "MP3"
            let sampleRate = isHiRes ? 96_000 : 44_100
            let bitDepth = isHiRes ? 24 : 16
            let bitrate = isLossless ? (isHiRes ? 2800 : 950) : 320
            let artHash = String(format: "art-%05d", a)
            let dateAdded = baseTimestamp + Double(a)
            let artistJSON = "[\"\(artist)\"]"
            let genreJSON = "[\"\(genre)\"]"

            for t in 1...tracksPerAlbum {
                sqlite3_reset(s)
                sqlite3_clear_bindings(s)
                let idStr = UUID().uuidString
                let title = String(format: "Track %02d of %@", t, album)
                let path = "/Volumes/Music/\(artist)/\(album)/\(String(format: "%02d", t)).\(format)"

                bindText(1, idStr)
                bindText(2, path)
                sqlite3_bind_double(s, 3, dateAdded)
                sqlite3_bind_double(s, 4, dateAdded)
                bindText(5, format)
                bindText(6, codec)
                sqlite3_bind_int(s, 7, Int32(sampleRate))
                sqlite3_bind_int(s, 8, Int32(bitDepth))
                sqlite3_bind_int(s, 9, Int32(bitrate))
                sqlite3_bind_double(s, 10, 210.0 + Double(t))
                sqlite3_bind_int(s, 11, isLossless ? 1 : 0)
                sqlite3_bind_int(s, 12, isHiRes ? 1 : 0)
                bindText(13, artHash)
                bindText(14, title)
                bindText(15, artistJSON)
                bindText(16, album)
                bindText(17, artistJSON)
                bindText(18, genreJSON)
                sqlite3_bind_int(s, 19, Int32(t))
                sqlite3_bind_int(s, 20, Int32(year))
                bindText(21, artist)
                bindText(22, artist)
                bindText(23, genre)
                bindText(24, title)
                bindText(25, album)
                bindText(26, artist)
                bindText(27, artist)
                bindText(28, releaseType)

                guard sqlite3_step(s) == SQLITE_DONE else {
                    XCTFail("Bulk seed failed: \(String(cString: sqlite3_errmsg(h)))")
                    return
                }
            }
        }
        // Invalidate materialized stats so rebuildLibraryStats / fetchLibraryStats reflects exact bulk-seeded count
        XCTAssertEqual(sqlite3_exec(h, "UPDATE library_stats_totals SET initialized = 0; COMMIT; ANALYZE;", nil, nil, nil), SQLITE_OK)
    }

    // MARK: - 1. AlbumGridNavigator Pure Logic Unit Tests

    func testNavigatorEmptyGridReturnsNilAndIgnored() {
        for dir in [
            AlbumGridNavigator.Direction.left,
            .right, .up, .down, .home, .end
        ] {
            XCTAssertNil(AlbumGridNavigator.move(currentIndex: nil, direction: dir, itemCount: 0, columnsCount: 4))
            XCTAssertNil(AlbumGridNavigator.move(currentIndex: 0, direction: dir, itemCount: 0, columnsCount: 4))
        }
        XCTAssertEqual(AlbumGridNavigator.handleReturn(focusedIndex: 0, expandedIndex: nil, itemCount: 0), .none)
        XCTAssertEqual(
            AlbumGridNavigator.handleSpace(focusedIndex: 0, itemCount: 0, isEditingText: false, isFocusedAlbumCurrent: false),
            .ignored
        )
        XCTAssertNil(AlbumGridNavigator.moveID(currentID: nil, in: [], direction: .right, columnsCount: 4))
    }

    func testNavigatorLeftRightClampingAndInitialSelection() {
        // From nil -> first item
        XCTAssertEqual(AlbumGridNavigator.move(currentIndex: nil, direction: .right, itemCount: 10, columnsCount: 4), 0)
        XCTAssertEqual(AlbumGridNavigator.move(currentIndex: nil, direction: .left, itemCount: 10, columnsCount: 4), 0)

        // Left clamps at 0
        XCTAssertEqual(AlbumGridNavigator.move(currentIndex: 0, direction: .left, itemCount: 10, columnsCount: 4), 0)
        XCTAssertEqual(AlbumGridNavigator.move(currentIndex: 5, direction: .left, itemCount: 10, columnsCount: 4), 4)

        // Right clamps at count - 1
        XCTAssertEqual(AlbumGridNavigator.move(currentIndex: 0, direction: .right, itemCount: 10, columnsCount: 4), 1)
        XCTAssertEqual(AlbumGridNavigator.move(currentIndex: 9, direction: .right, itemCount: 10, columnsCount: 4), 9)

        // Out-of-bounds current index clamps cleanly
        XCTAssertEqual(AlbumGridNavigator.move(currentIndex: 99, direction: .left, itemCount: 10, columnsCount: 4), 8)
        XCTAssertEqual(AlbumGridNavigator.move(currentIndex: -5, direction: .right, itemCount: 10, columnsCount: 4), 1)
    }

    func testNavigatorUpDownAcrossDynamicColumnCounts2_4_6() {
        // 2 columns (10 items: rows [0,1], [2,3], [4,5], [6,7], [8,9])
        XCTAssertEqual(AlbumGridNavigator.move(currentIndex: 1, direction: .down, itemCount: 10, columnsCount: 2), 3)
        XCTAssertEqual(AlbumGridNavigator.move(currentIndex: 3, direction: .up, itemCount: 10, columnsCount: 2), 1)
        XCTAssertEqual(AlbumGridNavigator.move(currentIndex: 1, direction: .up, itemCount: 10, columnsCount: 2), 0)
        XCTAssertEqual(AlbumGridNavigator.move(currentIndex: 8, direction: .down, itemCount: 10, columnsCount: 2), 9)

        // 4 columns (10 items: rows [0,1,2,3], [4,5,6,7], [8,9])
        XCTAssertEqual(AlbumGridNavigator.move(currentIndex: 2, direction: .down, itemCount: 10, columnsCount: 4), 6)
        XCTAssertEqual(AlbumGridNavigator.move(currentIndex: 6, direction: .up, itemCount: 10, columnsCount: 4), 2)
        // Down from row 1 col 3 (index 7) into partial final row clamps cleanly to last item (9)
        XCTAssertEqual(AlbumGridNavigator.move(currentIndex: 7, direction: .down, itemCount: 10, columnsCount: 4), 9)
        // Up from top row clamps cleanly to 0
        XCTAssertEqual(AlbumGridNavigator.move(currentIndex: 2, direction: .up, itemCount: 10, columnsCount: 4), 0)

        // 6 columns (15 items: rows [0..5], [6..11], [12..14])
        XCTAssertEqual(AlbumGridNavigator.move(currentIndex: 3, direction: .down, itemCount: 15, columnsCount: 6), 9)
        XCTAssertEqual(AlbumGridNavigator.move(currentIndex: 9, direction: .down, itemCount: 15, columnsCount: 6), 14)
        XCTAssertEqual(AlbumGridNavigator.move(currentIndex: 13, direction: .up, itemCount: 15, columnsCount: 6), 7)
        XCTAssertEqual(AlbumGridNavigator.move(currentIndex: 7, direction: .up, itemCount: 15, columnsCount: 6), 1)
    }

    func testNavigatorDynamicColumnsCountFormula() {
        // cardSize 160, spacing 14 => each slot ~174pt
        XCTAssertEqual(AlbumGridNavigator.columnsCount(availableWidth: 360, cardSize: 160, spacing: 14), 2)
        XCTAssertEqual(AlbumGridNavigator.columnsCount(availableWidth: 700, cardSize: 160, spacing: 14), 4)
        XCTAssertEqual(AlbumGridNavigator.columnsCount(availableWidth: 1060, cardSize: 160, spacing: 14), 6)
        // Minimum 2 columns even on very narrow split views
        XCTAssertEqual(AlbumGridNavigator.columnsCount(availableWidth: 150, cardSize: 224, spacing: 14), 2)
    }

    func testNavigatorHomeEndReturnSpaceAndEscape() {
        // Home & End
        XCTAssertEqual(AlbumGridNavigator.move(currentIndex: nil, direction: .home, itemCount: 20, columnsCount: 4), 0)
        XCTAssertEqual(AlbumGridNavigator.move(currentIndex: 14, direction: .home, itemCount: 20, columnsCount: 4), 0)
        XCTAssertEqual(AlbumGridNavigator.move(currentIndex: nil, direction: .end, itemCount: 20, columnsCount: 4), 19)
        XCTAssertEqual(AlbumGridNavigator.move(currentIndex: 3, direction: .end, itemCount: 20, columnsCount: 4), 19)

        // Return: opens detail when closed; plays focused album when already expanded; opens new album if focus moved
        XCTAssertEqual(AlbumGridNavigator.handleReturn(focusedIndex: 4, expandedIndex: nil, itemCount: 10), .openDetail(index: 4))
        XCTAssertEqual(AlbumGridNavigator.handleReturn(focusedIndex: 4, expandedIndex: 4, itemCount: 10), .playFocusedAlbum(index: 4))
        XCTAssertEqual(AlbumGridNavigator.handleReturn(focusedIndex: 5, expandedIndex: 4, itemCount: 10), .openDetail(index: 5))
        XCTAssertEqual(AlbumGridNavigator.handleReturn(focusedIndex: nil, expandedIndex: nil, itemCount: 10), .none)

        // Escape: closes detail while keeping focus on the selected album card
        let escOpen = AlbumGridNavigator.handleEscape(focusedIndex: 4, expandedIndex: 4)
        XCTAssertTrue(escOpen.handled)
        XCTAssertEqual(escOpen.focusedIndex, 4)
        XCTAssertNil(escOpen.expandedIndex)

        let escClosed = AlbumGridNavigator.handleEscape(focusedIndex: 4, expandedIndex: nil)
        XCTAssertFalse(escClosed.handled)
        XCTAssertEqual(escClosed.focusedIndex, 4)
        XCTAssertNil(escClosed.expandedIndex)

        // Space: ignored when editing text; toggles play/pause when focused album is currently loaded; plays otherwise
        XCTAssertEqual(
            AlbumGridNavigator.handleSpace(focusedIndex: 2, itemCount: 10, isEditingText: true, isFocusedAlbumCurrent: false),
            .ignored
        )
        XCTAssertEqual(
            AlbumGridNavigator.handleSpace(focusedIndex: 2, itemCount: 10, isEditingText: false, isFocusedAlbumCurrent: true),
            .togglePlayPause
        )
        XCTAssertEqual(
            AlbumGridNavigator.handleSpace(focusedIndex: 2, itemCount: 10, isEditingText: false, isFocusedAlbumCurrent: false),
            .playFocusedAlbum(index: 2)
        )

        // Inline detail split point stays aligned to end of expanded row
        XCTAssertEqual(AlbumGridNavigator.inlineDetailSplitIndex(expandedIndex: 0, itemCount: 10, columnsCount: 4), 4)
        XCTAssertEqual(AlbumGridNavigator.inlineDetailSplitIndex(expandedIndex: 5, itemCount: 10, columnsCount: 4), 8)
        XCTAssertEqual(AlbumGridNavigator.inlineDetailSplitIndex(expandedIndex: 9, itemCount: 10, columnsCount: 4), 10)

        // ID-based convenience helper
        let ids = ["a", "b", "c", "d", "e", "f"]
        XCTAssertEqual(AlbumGridNavigator.moveID(currentID: "b", in: ids, direction: .down, columnsCount: 3), "e")
        XCTAssertEqual(AlbumGridNavigator.moveID(currentID: "e", in: ids, direction: .end, columnsCount: 3), "f")
        XCTAssertEqual(AlbumGridNavigator.moveID(currentID: "f", in: ids, direction: .home, columnsCount: 3), "a")
    }

    // MARK: - 2. Small-Library Reactivity & View Construction

    func testSmallLibraryViewModelReactivityAndViewConstruction() async throws {
        let state = AppState(
            appDataDirectory: tempDir.appendingPathComponent("SmallLib"),
            inMemory: true,
            launchOverrides: LaunchOverrides(suppressOnboarding: true)
        )
        await state.ensureBootstrapped()

        let tracks = [
            Track(
                filePath: "/music/kob/01.flac", format: .flac, sampleRate: 96_000, bitDepth: 24,
                durationSeconds: 300, isLossless: true, isHiRes: true, artworkHash: "hash-kob",
                title: "So What", artists: ["Miles Davis"], album: "Kind of Blue",
                albumArtists: ["Miles Davis"], genres: ["Jazz"], trackNumber: 1, discNumber: 1, year: 1959
            ),
            Track(
                filePath: "/music/vv/01.mp3", format: .mp3, sampleRate: 44_100, bitDepth: 16, bitrateKbps: 320,
                durationSeconds: 240, isLossless: false, isHiRes: false,
                title: "Gloria's Step", artists: ["Bill Evans"], album: "Sunday at the Village Vanguard (Live)",
                albumArtists: ["Bill Evans"], genres: ["Jazz"], trackNumber: 1, discNumber: 1, year: 1961
            )
        ]
        try await state.database.upsertTracks(tracks)
        await state.reloadTracksFromDatabase()

        let vm = AlbumGridViewModel()
        await vm.loadNow(appState: state, query: AlbumGridQueryState())

        XCTAssertFalse(vm.isUsingSQLiteBacking)
        XCTAssertEqual(vm.albums.count, 2)
        XCTAssertEqual(vm.presentTypeCounts.count, 2)

        // Quality filter Hi-Res
        await vm.loadNow(appState: state, query: AlbumGridQueryState(qualityFilter: .hiRes))
        XCTAssertEqual(vm.albums.map(\.album), ["Kind of Blue"])

        // Expand album & verify tracks
        let kob = try XCTUnwrap(vm.albums.first)
        await vm.expandAlbum(kob, appState: state)
        XCTAssertEqual(vm.expandedAlbumID, kob.id)
        XCTAssertEqual(vm.expandedAlbumTracks.map(\.title), ["So What"])

        // Hosting view builds cleanly
        _ = NSHostingView(rootView: AlbumGridView().environmentObject(state))
    }

    // MARK: - 3. Read-Only Cover Update Refreshes Album Card in Virtualized Mode

    func testReadOnlyCoverUpdateRefreshesAlbumCardInVirtualizedMode() async throws {
        let dataDir = tempDir.appendingPathComponent("VirtualizedCover")
        try FileManager.default.createDirectory(at: dataDir, withIntermediateDirectories: true)

        let audioFileURL = tempDir.appendingPathComponent("virtualized_readonly_track.flac")
        let sentinelBytes = Data("SENTINEL-READONLY-AUDIO-BYTES".utf8)
        try sentinelBytes.write(to: audioFileURL)

        let state = AppState(
            appDataDirectory: dataDir,
            inMemory: false,
            launchOverrides: LaunchOverrides(suppressOnboarding: true)
        )
        await state.ensureBootstrapped()
        state.preferences.tagWritePolicy = .neverModifyFiles
        // Force virtualized mode at 10 tracks so `allTracks` stays empty like a 50k/200k catalog
        state.virtualizationThreshold = 10

        var seeded: [Track] = []
        for a in 0..<5 {
            for t in 1...4 {
                let path = (a == 0 && t == 1)
                    ? audioFileURL.path
                    : "/Volumes/Music/Artist \(a)/Album \(a)/\(t).flac"
                seeded.append(Track(
                    filePath: path,
                    format: .flac,
                    sampleRate: 44_100,
                    bitDepth: 16,
                    durationSeconds: 200,
                    isLossless: true,
                    artworkHash: nil,
                    title: "Track \(t)",
                    artists: ["Artist \(a)"],
                    album: "Album \(a)",
                    albumArtists: ["Artist \(a)"],
                    genres: ["Jazz"],
                    trackNumber: t,
                    discNumber: 1,
                    year: 2000 + a
                ))
            }
        }
        try await state.database.upsertTracks(seeded)
        await state.reloadTracksFromDatabase()

        XCTAssertTrue(state.isVirtualizedLibraryMode, "Library must enter virtualized mode")
        XCTAssertTrue(state.allTracks.isEmpty, "Virtualized mode must keep allTracks empty")
        XCTAssertTrue(state.shouldUseSQLiteAlbumSummaries)

        let vm = AlbumGridViewModel()
        let query = AlbumGridQueryState()
        await vm.loadNow(appState: state, query: query)
        XCTAssertTrue(vm.isUsingSQLiteBacking)
        XCTAssertEqual(vm.albums.count, 5)

        let targetCardBefore = try XCTUnwrap(vm.albums.first(where: { $0.album == "Album 0" }))
        XCTAssertNil(targetCardBefore.artworkHash)

        // Expand Album 0 before cover update so we also verify detail panel track refresh
        await vm.expandAlbum(targetCardBefore, appState: state)
        XCTAssertEqual(vm.expandedAlbumTracks.count, 4)
        XCTAssertTrue(vm.expandedAlbumTracks.allSatisfy { $0.artworkHash == nil })

        // Apply read-only cover update in virtualized mode
        let coverPNG = try makeSolidPNG(width: 600, height: 600, r: 194, g: 67, b: 14)
        let revBefore = state.artworkCacheRevision
        let newHash = await state.applyReadOnlyAlbumCover(
            imageData: coverPNG,
            album: "Album 0",
            albumArtist: "Artist 0"
        )
        let unwrappedHash = try XCTUnwrap(newHash)
        XCTAssertGreaterThan(state.artworkCacheRevision, revBefore)
        XCTAssertTrue(state.allTracks.isEmpty, "Read-only cover update must NOT hydrate allTracks in virtualized mode")

        // Verify audio file on disk was NEVER modified
        let diskBytesAfter = try Data(contentsOf: audioFileURL)
        XCTAssertEqual(diskBytesAfter, sentinelBytes, "Read-only cover update must never modify audio files on disk")

        // Refresh ViewModel (just as AlbumGridView.onChange(artworkCacheRevision) triggers)
        await vm.loadNow(appState: state, query: query)
        let targetCardAfter = try XCTUnwrap(vm.albums.first(where: { $0.album == "Album 0" }))
        XCTAssertEqual(targetCardAfter.artworkHash, unwrappedHash, "Album card artworkHash must update cleanly in virtualized mode")
        XCTAssertEqual(vm.expandedAlbumTracks.count, 4)
        XCTAssertTrue(vm.expandedAlbumTracks.allSatisfy { $0.artworkHash == unwrappedHash })
        XCTAssertTrue(vm.expandedAlbumTracks.allSatisfy { $0.userEditedFields.contains(TrackMetadataField.artwork.rawValue) })

        // Verify ArtworkImageCache can immediately serve the new thumbnail
        let cachedThumb = await state.artworkCache.loadThumbnail(
            hash: unwrappedHash,
            maxPixelSize: 320,
            database: state.database,
            fallbackFilePath: nil
        )
        XCTAssertNotNil(cachedThumb, "Updated album cover thumbnail must resolve from ArtworkImageCache")
    }

    private func shouldRunScaleBenchmark() -> Bool {
        if ProcessInfo.processInfo.environment["SONOKEEP_RUN_SCALE_BENCHMARKS"] == "1" {
            return true
        }
        return ProcessInfo.processInfo.arguments.contains { arg in
            arg.contains("testAlbumGridViewModel50kAnd200k") || arg.contains("50kAnd200k")
        }
    }

    // MARK: - 4. Always-On Fast Virtualized AlbumGridViewModel Verification (1,000 tracks)

    func testAlbumGridViewModelVirtualizedScaleOperationsFast() async throws {
        let dataDir = tempDir.appendingPathComponent("Scale1kAppData")
        try FileManager.default.createDirectory(at: dataDir, withIntermediateDirectories: true)
        let dbURL = dataDir.appendingPathComponent("library.sqlite")

        do {
            let initDB = try LibraryDatabase(url: dbURL)
            await initDB.close()
        }

        // Seed 1,000 tracks (100 albums x 10 tracks) with virtualizationThreshold = 100
        try bulkSeedTracks(dbURL: dbURL, albumStartIndex: 0, albumCount: 100, tracksPerAlbum: 10)
        let state = AppState(
            appDataDirectory: dataDir,
            inMemory: false,
            launchOverrides: LaunchOverrides(suppressOnboarding: true)
        )
        XCTAssertEqual(state.virtualizationThreshold, 10_000)
        state.virtualizationThreshold = 100
        await state.ensureBootstrapped()
        defer { Task { await state.database.close() } }

        XCTAssertEqual(state.libraryStats.totalTracks, 1_000)
        XCTAssertTrue(state.isVirtualizedLibraryMode)
        XCTAssertTrue(state.allTracks.isEmpty, "Virtualized launch must never hydrate allTracks")

        let vm = AlbumGridViewModel()

        // 1. Open all 100 albums via SQLite backing
        await vm.loadNow(appState: state, query: AlbumGridQueryState(sortOption: .artist))
        XCTAssertTrue(vm.isUsingSQLiteBacking)
        XCTAssertEqual(vm.albums.count, 100)
        XCTAssertTrue(state.allTracks.isEmpty)

        // Progressive slice & ensureRendered
        let midSlice = vm.visibleSlice(offset: 40, limit: 20)
        vm.ensureRendered(through: 99)
        XCTAssertEqual(midSlice.count, 20)
        XCTAssertEqual(vm.renderedAlbums.count, 100)

        // 2. Quality filters: Hi-Res & Lossless
        await vm.loadNow(appState: state, query: AlbumGridQueryState(qualityFilter: .hiRes, sortOption: .title))
        XCTAssertEqual(vm.albums.count, 20)

        await vm.loadNow(appState: state, query: AlbumGridQueryState(qualityFilter: .lossless, sortOption: .title))
        XCTAssertEqual(vm.albums.count, 75)

        // 3. Search filter
        await vm.loadNow(appState: state, query: AlbumGridQueryState(sortOption: .title, searchQuery: "Album 0009"))
        // Song titles count too, as in a small library, so a few other albums come along.
        XCTAssertEqual(vm.albums.filter { $0.album.contains("Album 0009") }.count, 10)
        XCTAssertLessThan(vm.albums.count, 30)

        // 4. Paginated SQLite slice
        let page = await vm.fetchPage(
            appState: state,
            query: AlbumGridQueryState(sortOption: .yearNewest),
            offset: 20,
            limit: 25
        )
        XCTAssertEqual(page.count, 25)

        // 5. On-demand album expansion
        await vm.loadNow(appState: state, query: AlbumGridQueryState(sortOption: .artist))
        let targetAlbum = try XCTUnwrap(vm.albums.first(where: { $0.album == "Album 00050" }))
        await vm.expandAlbum(targetAlbum, appState: state)
        XCTAssertEqual(vm.expandedAlbumTracks.count, 10)
        XCTAssertEqual(vm.expandedAlbumTracks.first?.trackNumber, 1)
        XCTAssertEqual(vm.expandedAlbumTracks.last?.trackNumber, 10)

        // 6. Playback launch via on-demand tracks without hydrating allTracks
        let playedTracks = await vm.playAlbum(targetAlbum, appState: state)
        XCTAssertEqual(playedTracks.count, 10)
        XCTAssertEqual(state.queueTrackIDs.count, 10)
        XCTAssertEqual(state.queueTrackIDs.first, playedTracks.first?.id)
        XCTAssertTrue(state.allTracks.isEmpty, "Playing an album in virtualized mode must keep allTracks empty")
    }

    // MARK: - 5. 50,000 & 200,000 Track Scale Benchmark (Opt-in via SONOKEEP_RUN_SCALE_BENCHMARKS=1 or --filter)

    func testAlbumGridViewModel50kAnd200kScaleBenchmarks() async throws {
        try XCTSkipUnless(
            shouldRunScaleBenchmark(),
            "Skipping heavy 50k/200k AlbumGridViewModel benchmark unless explicitly invoked with --filter testAlbumGridViewModel50kAnd200kScaleBenchmarks or SONOKEEP_RUN_SCALE_BENCHMARKS=1"
        )
        let dataDir = tempDir.appendingPathComponent("Scale200kAppData")
        try FileManager.default.createDirectory(at: dataDir, withIntermediateDirectories: true)
        let dbURL = dataDir.appendingPathComponent("library.sqlite")

        // Initialize schema v5 once before raw SQLite bulk seed
        do {
            let initDB = try LibraryDatabase(url: dbURL)
            await initDB.close()
        }

        // ============================================================
        // STAGE A: 50,000 tracks (5,000 albums x 10 tracks)
        // ============================================================
        try bulkSeedTracks(dbURL: dbURL, albumStartIndex: 0, albumCount: 5_000, tracksPerAlbum: 10)
        do {
            let state50k = AppState(
                appDataDirectory: dataDir,
                inMemory: false,
                launchOverrides: LaunchOverrides(suppressOnboarding: true)
            )
            await state50k.ensureBootstrapped()

            XCTAssertEqual(state50k.libraryStats.totalTracks, 50_000)
            XCTAssertTrue(state50k.isVirtualizedLibraryMode)
            XCTAssertTrue(state50k.allTracks.isEmpty, "50k launch must never hydrate allTracks")

            let vm = AlbumGridViewModel()
            let rssBefore = currentResidentMemoryMB()

            // 1. Open latency (all 5,000 albums)
            let tOpen = CFAbsoluteTimeGetCurrent()
            await vm.loadNow(appState: state50k, query: AlbumGridQueryState(sortOption: .artist))
            let open50kMs = (CFAbsoluteTimeGetCurrent() - tOpen) * 1000.0
            XCTAssertTrue(vm.isUsingSQLiteBacking)
            XCTAssertEqual(vm.albums.count, 5_000)
            XCTAssertEqual(vm.renderedAlbums.count, AlbumGridViewModel.defaultRenderBatchSize)
            XCTAssertTrue(state50k.allTracks.isEmpty, "Opening Albums at 50k must never load allTracks")

            // 2. Quality filters: Hi-Res & Lossless
            let tHiRes = CFAbsoluteTimeGetCurrent()
            await vm.loadNow(appState: state50k, query: AlbumGridQueryState(qualityFilter: .hiRes, sortOption: .title))
            let hiRes50kMs = (CFAbsoluteTimeGetCurrent() - tHiRes) * 1000.0
            XCTAssertEqual(vm.albums.count, 1_000)

            let tLossless = CFAbsoluteTimeGetCurrent()
            await vm.loadNow(appState: state50k, query: AlbumGridQueryState(qualityFilter: .lossless, sortOption: .title))
            let lossless50kMs = (CFAbsoluteTimeGetCurrent() - tLossless) * 1000.0
            XCTAssertEqual(vm.albums.count, 3_750)

            // 3. Search filter
            let tSearch = CFAbsoluteTimeGetCurrent()
            await vm.loadNow(appState: state50k, query: AlbumGridQueryState(sortOption: .title, searchQuery: "Album 0499"))
            let search50kMs = (CFAbsoluteTimeGetCurrent() - tSearch) * 1000.0
            // Song titles count too, as in a small library, so a few other albums come along.
            XCTAssertEqual(vm.albums.filter { $0.album.contains("Album 0499") }.count, 10)
            XCTAssertLessThan(vm.albums.count, 30)

            // 4. Pagination / scroll slice latency
            let tPage = CFAbsoluteTimeGetCurrent()
            let page50k = await vm.fetchPage(
                appState: state50k,
                query: AlbumGridQueryState(sortOption: .yearNewest),
                offset: 1_000,
                limit: 100
            )
            let page50kMs = (CFAbsoluteTimeGetCurrent() - tPage) * 1000.0
            XCTAssertEqual(page50k.count, 100)

            // Reload full list for detail + playback test
            await vm.loadNow(appState: state50k, query: AlbumGridQueryState(sortOption: .artist))
            let targetAlbum = try XCTUnwrap(vm.albums.first(where: { $0.album == "Album 02500" }))

            // 5. On-demand album expansion
            let tExpand = CFAbsoluteTimeGetCurrent()
            await vm.expandAlbum(targetAlbum, appState: state50k)
            let expand50kMs = (CFAbsoluteTimeGetCurrent() - tExpand) * 1000.0
            XCTAssertEqual(vm.expandedAlbumTracks.count, 10)
            XCTAssertEqual(vm.expandedAlbumTracks.first?.trackNumber, 1)
            XCTAssertEqual(vm.expandedAlbumTracks.last?.trackNumber, 10)

            // 6. Playback launch via on-demand tracks
            let tPlay = CFAbsoluteTimeGetCurrent()
            let playedTracks = await vm.playAlbum(targetAlbum, appState: state50k)
            let play50kMs = (CFAbsoluteTimeGetCurrent() - tPlay) * 1000.0
            XCTAssertEqual(playedTracks.count, 10)
            XCTAssertEqual(state50k.queueTrackIDs.count, 10)
            XCTAssertEqual(state50k.queueTrackIDs.first, playedTracks.first?.id)
            XCTAssertTrue(state50k.allTracks.isEmpty, "Playing an album at 50k must keep allTracks empty")

            let rssAfter = currentResidentMemoryMB()
            print(String(
                format: "[METRIC] [50K] albums=%d open=%.1fms hiRes=%.1fms lossless=%.1fms search=%.1fms page100=%.1fms expand=%.2fms playAlbum=%.2fms rss=%.1fMB (delta=+%.1fMB)",
                vm.albums.count, open50kMs, hiRes50kMs, lossless50kMs, search50kMs, page50kMs, expand50kMs, play50kMs, rssAfter, max(0, rssAfter - rssBefore)
            ))

            XCTAssertLessThan(open50kMs, timeLimit(400), "50k AlbumGridViewModel open must stay fast")
            XCTAssertLessThan(expand50kMs, timeLimit(50), "50k on-demand album expansion must stay fast")

            await state50k.database.close()
        }

        // ============================================================
        // STAGE B: Extend to 200,000 tracks (20,000 albums x 10 tracks)
        // ============================================================
        try bulkSeedTracks(dbURL: dbURL, albumStartIndex: 5_000, albumCount: 15_000, tracksPerAlbum: 10)
        do {
            let state200k = AppState(
                appDataDirectory: dataDir,
                inMemory: false,
                launchOverrides: LaunchOverrides(suppressOnboarding: true)
            )
            await state200k.ensureBootstrapped()

            XCTAssertEqual(state200k.libraryStats.totalTracks, 200_000)
            XCTAssertTrue(state200k.isVirtualizedLibraryMode)
            XCTAssertTrue(state200k.allTracks.isEmpty, "200k launch must never hydrate allTracks")

            let vm = AlbumGridViewModel()

            // Warm SQLite mmap page cache once via a quick page query, then measure realistic steady-state timings
            _ = await vm.fetchPage(appState: state200k, query: AlbumGridQueryState(), offset: 0, limit: 50)
            let rssAfterWarmup = currentResidentMemoryMB()

            // 1. Open latency (all 20,000 albums)
            let tOpen = CFAbsoluteTimeGetCurrent()
            await vm.loadNow(appState: state200k, query: AlbumGridQueryState(sortOption: .artist))
            let open200kMs = (CFAbsoluteTimeGetCurrent() - tOpen) * 1000.0
            XCTAssertTrue(vm.isUsingSQLiteBacking)
            XCTAssertEqual(vm.albums.count, 20_000)
            XCTAssertEqual(vm.renderedAlbums.count, AlbumGridViewModel.defaultRenderBatchSize)
            XCTAssertTrue(state200k.allTracks.isEmpty, "Opening Albums at 200k must never load allTracks")

            // Verify progressive scroll window & End jump
            let tSlice = CFAbsoluteTimeGetCurrent()
            let midSlice = vm.visibleSlice(offset: 10_000, limit: 100)
            vm.ensureRendered(through: 19_999)
            let slice200kMs = (CFAbsoluteTimeGetCurrent() - tSlice) * 1000.0
            XCTAssertEqual(midSlice.count, 100)
            XCTAssertEqual(vm.renderedAlbums.count, 20_000)

            // 2. Quality filters: Hi-Res & Lossless
            let tHiRes = CFAbsoluteTimeGetCurrent()
            await vm.loadNow(appState: state200k, query: AlbumGridQueryState(qualityFilter: .hiRes, sortOption: .title))
            let hiRes200kMs = (CFAbsoluteTimeGetCurrent() - tHiRes) * 1000.0
            XCTAssertEqual(vm.albums.count, 4_000)

            let tLossless = CFAbsoluteTimeGetCurrent()
            await vm.loadNow(appState: state200k, query: AlbumGridQueryState(qualityFilter: .lossless, sortOption: .title))
            let lossless200kMs = (CFAbsoluteTimeGetCurrent() - tLossless) * 1000.0
            XCTAssertEqual(vm.albums.count, 15_000)

            // 3. Search filter
            let tSearch = CFAbsoluteTimeGetCurrent()
            await vm.loadNow(appState: state200k, query: AlbumGridQueryState(sortOption: .title, searchQuery: "Album 1999"))
            let search200kMs = (CFAbsoluteTimeGetCurrent() - tSearch) * 1000.0
            // Song titles count too, as in a small library, so a few other albums come along.
            XCTAssertEqual(vm.albums.filter { $0.album.contains("Album 1999") }.count, 10)
            XCTAssertLessThan(vm.albums.count, 30)

            // 4. Paginated SQLite slice
            let tPage = CFAbsoluteTimeGetCurrent()
            let page200k = await vm.fetchPage(
                appState: state200k,
                query: AlbumGridQueryState(sortOption: .yearNewest),
                offset: 5_000,
                limit: 100
            )
            let page200kMs = (CFAbsoluteTimeGetCurrent() - tPage) * 1000.0
            XCTAssertEqual(page200k.count, 100)

            // 5. On-demand album expansion
            await vm.loadNow(appState: state200k, query: AlbumGridQueryState(sortOption: .artist))
            let targetAlbum = try XCTUnwrap(vm.albums.first(where: { $0.album == "Album 15000" }))

            let tExpand = CFAbsoluteTimeGetCurrent()
            await vm.expandAlbum(targetAlbum, appState: state200k)
            let expand200kMs = (CFAbsoluteTimeGetCurrent() - tExpand) * 1000.0
            XCTAssertEqual(vm.expandedAlbumTracks.count, 10)
            XCTAssertEqual(vm.expandedAlbumTracks.first?.trackNumber, 1)
            XCTAssertEqual(vm.expandedAlbumTracks.last?.trackNumber, 10)

            // 6. Playback launch via on-demand album tracks
            let tPlay = CFAbsoluteTimeGetCurrent()
            let playedTracks = await vm.playAlbum(targetAlbum, appState: state200k)
            let play200kMs = (CFAbsoluteTimeGetCurrent() - tPlay) * 1000.0
            XCTAssertEqual(playedTracks.count, 10)
            XCTAssertEqual(state200k.queueTrackIDs.count, 10)
            XCTAssertEqual(state200k.queueTrackIDs.first, playedTracks.first?.id)
            XCTAssertTrue(state200k.allTracks.isEmpty, "Playing an album at 200k must keep allTracks empty")

            let rssAfter = currentResidentMemoryMB()
            let rssDelta = max(0, rssAfter - rssAfterWarmup)
            print(String(
                format: "[METRIC] [200K] albums=%d open=%.1fms hiRes=%.1fms lossless=%.1fms search=%.1fms page100=%.1fms slice=%.2fms expand=%.2fms playAlbum=%.2fms rss=%.1fMB (delta=+%.1fMB)",
                vm.albums.count, open200kMs, hiRes200kMs, lossless200kMs, search200kMs, page200kMs, slice200kMs, expand200kMs, play200kMs, rssAfter, rssDelta
            ))

            XCTAssertLessThan(open200kMs, timeLimit(500), "200k AlbumGridViewModel open must stay fast")
            XCTAssertLessThan(expand200kMs, timeLimit(50), "200k on-demand album expansion must stay fast")
            XCTAssertLessThan(rssDelta, 80.0, "200k AlbumGridViewModel heap RSS growth must remain bounded")

            await state200k.database.close()
        }
    }

    // MARK: - 6. C1: Virtualized Library `.albums` (and ^⌘3 Albums Layout) & `.inbox` Never Hydrate `allTracks`

    func testC1Virtualized50kAlbumsAndInboxNeverHydrateAllTracks() async throws {
        let dataDir = tempDir.appendingPathComponent("C1VirtualizedAlbums")
        try FileManager.default.createDirectory(at: dataDir, withIntermediateDirectories: true)
        let dbURL = dataDir.appendingPathComponent("library.sqlite")

        do {
            let initDB = try LibraryDatabase(url: dbURL)
            await initDB.close()
        }

        // Seed 1,000 tracks (100 albums x 10 tracks) with virtualizationThreshold = 100
        try bulkSeedTracks(dbURL: dbURL, albumStartIndex: 0, albumCount: 100, tracksPerAlbum: 10)

        let state = AppState(
            appDataDirectory: dataDir,
            inMemory: false,
            launchOverrides: LaunchOverrides(suppressOnboarding: true)
        )
        state.virtualizationThreshold = 100
        await state.ensureBootstrapped()
        defer { Task { await state.database.close() } }

        XCTAssertEqual(state.libraryStats.totalTracks, 1_000)
        XCTAssertTrue(state.isVirtualizedLibraryMode, "Virtualized library must launch in virtualized mode")
        XCTAssertTrue(state.allTracks.isEmpty, "Launch must keep allTracks empty")

        // 1. Direct navigation to `.albums` must NOT trigger `ensureAllTracksHydratedIfNeeded()`
        state.destination = .albums
        try await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertTrue(state.allTracks.isEmpty, "C1: Setting destination = .albums must NEVER hydrate allTracks")
        XCTAssertTrue(state.displayedTracks.isEmpty, "C1: .albums must keep displayedTracks empty in virtualized mode")

        // 2. Switching via ^⌘3 / Albums built-in layout must ALSO keep `allTracks` empty
        state.applyBuiltInLayout(.songs, persist: false, recordUndo: false)
        state.applyBuiltInLayout(.albums, persist: false, recordUndo: false)
        XCTAssertEqual(state.destination, .albums)
        try await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertTrue(state.allTracks.isEmpty, "C1: Switching to Albums layout (^⌘3) must NEVER hydrate allTracks")

        // 3. AlbumGridViewModel loads all 100 albums directly from SQLite without touching allTracks
        let vm = AlbumGridViewModel()
        await vm.loadNow(appState: state, query: AlbumGridQueryState(sortOption: .artist))
        XCTAssertTrue(vm.isUsingSQLiteBacking)
        XCTAssertEqual(vm.albums.count, 100, "AlbumGridViewModel must load all 100 albums from SQLite")
        XCTAssertTrue(vm.anniversaries.isEmpty, "Virtualized AlbumGridViewModel must not run OnThisDay over allTracks")
        XCTAssertTrue(state.allTracks.isEmpty, "Loading albums must keep allTracks empty")

        // 4. Switching to `.inbox` must ALSO stay virtualized without hydrating allTracks
        state.destination = .inbox
        try await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertTrue(state.allTracks.isEmpty, "C1: Setting destination = .inbox must NEVER hydrate allTracks")
        XCTAssertTrue(state.displayedTracks.isEmpty)
    }
}

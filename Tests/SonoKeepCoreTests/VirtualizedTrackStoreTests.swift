import XCTest
import SQLite3
@testable import SonoKeepCore

final class VirtualizedTrackStoreTests: XCTestCase {

    private func tempDirURL() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("SonoKeepVirtualizedTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    func testSchemaV3ToV4MigrationAndNewTablesRoundTrip() async throws {
        let dir = try tempDirURL()
        defer { try? FileManager.default.removeItem(at: dir) }

        let dbURL = dir.appendingPathComponent("legacy-v3.sqlite")
        let trackID = UUID()

        // Seed a realistic v3 database (missing v4 columns and play_events / sonic_features / inbox_items)
        var rawHandle: OpaquePointer?
        XCTAssertEqual(sqlite3_open_v2(dbURL.path, &rawHandle, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nil), SQLITE_OK)
        guard let h = rawHandle else {
            XCTFail("Failed to open raw v3 DB")
            return
        }

        let v3SQL = """
        CREATE TABLE schema_version (version INTEGER PRIMARY KEY, applied_at REAL NOT NULL);
        CREATE TABLE sources (
            id TEXT PRIMARY KEY,
            name TEXT NOT NULL,
            root_path TEXT NOT NULL UNIQUE,
            volume_uuid TEXT,
            volume_name TEXT,
            is_external INTEGER NOT NULL DEFAULT 0,
            is_network INTEGER NOT NULL DEFAULT 0,
            is_online INTEGER NOT NULL DEFAULT 1,
            management_mode TEXT NOT NULL,
            managed_pattern TEXT NOT NULL,
            filter_json TEXT NOT NULL,
            watch_enabled INTEGER NOT NULL DEFAULT 1,
            is_inbox INTEGER NOT NULL DEFAULT 0,
            last_scan_date REAL,
            bookmark_data BLOB
        );
        CREATE TABLE tracks (
            id TEXT PRIMARY KEY,
            source_id TEXT REFERENCES sources(id) ON DELETE SET NULL,
            file_path TEXT NOT NULL,
            volume_uuid TEXT,
            relative_path TEXT,
            is_offline INTEGER NOT NULL DEFAULT 0,
            file_size INTEGER NOT NULL DEFAULT 0,
            file_hash TEXT,
            audio_fingerprint TEXT,
            date_added REAL NOT NULL,
            date_modified REAL NOT NULL,
            is_corrupt INTEGER NOT NULL DEFAULT 0,
            corruption_reason TEXT,
            format TEXT NOT NULL,
            tag_types_json TEXT NOT NULL,
            codec_name TEXT NOT NULL,
            sample_rate INTEGER NOT NULL DEFAULT 44100,
            bit_depth INTEGER NOT NULL DEFAULT 16,
            channels INTEGER NOT NULL DEFAULT 2,
            bitrate_kbps INTEGER NOT NULL DEFAULT 0,
            duration_seconds REAL NOT NULL DEFAULT 0,
            is_lossless INTEGER NOT NULL DEFAULT 0,
            is_hires INTEGER NOT NULL DEFAULT 0,
            cue_sheet_path TEXT,
            cue_track_number INTEGER,
            cue_start_seconds REAL,
            cue_end_seconds REAL,
            replaygain_track_db REAL,
            replaygain_track_peak REAL,
            replaygain_album_db REAL,
            replaygain_album_peak REAL,
            dynamic_range_dr INTEGER,
            peak_to_loudness_ratio REAL,
            waveform_blob BLOB,
            artwork_hash TEXT,
            artwork_width INTEGER NOT NULL DEFAULT 0,
            artwork_height INTEGER NOT NULL DEFAULT 0,
            has_front_cover INTEGER NOT NULL DEFAULT 0,
            has_back_cover INTEGER NOT NULL DEFAULT 0,
            has_booklet INTEGER NOT NULL DEFAULT 0,
            lyrics_plain TEXT,
            lyrics_synced_lrc TEXT,
            title TEXT NOT NULL,
            artists_json TEXT NOT NULL,
            album TEXT NOT NULL,
            album_artists_json TEXT NOT NULL,
            genres_json TEXT NOT NULL,
            track_number INTEGER,
            track_total INTEGER,
            disc_number INTEGER,
            disc_total INTEGER,
            year INTEGER,
            original_year INTEGER,
            release_date TEXT,
            comment TEXT,
            grouping TEXT,
            copyright TEXT,
            isrc TEXT,
            barcode TEXT,
            catalog_number TEXT,
            record_label TEXT,
            bpm INTEGER,
            musical_key TEXT,
            is_compilation INTEGER NOT NULL DEFAULT 0,
            is_gapless INTEGER NOT NULL DEFAULT 0,
            sort_title TEXT,
            sort_artist TEXT,
            sort_album TEXT,
            sort_album_artist TEXT,
            sort_composer TEXT,
            composers_json TEXT NOT NULL,
            work TEXT,
            movement TEXT,
            movement_number INTEGER,
            movement_total INTEGER,
            conductors_json TEXT NOT NULL,
            performers_json TEXT NOT NULL,
            orchestra TEXT,
            moods_json TEXT NOT NULL,
            styles_json TEXT NOT NULL,
            custom_fields_json TEXT NOT NULL,
            mb_track_id TEXT,
            mb_recording_id TEXT,
            mb_release_id TEXT,
            mb_artist_id TEXT,
            discogs_release_id TEXT,
            rating INTEGER NOT NULL DEFAULT 0,
            play_count INTEGER NOT NULL DEFAULT 0,
            skip_count INTEGER NOT NULL DEFAULT 0,
            last_played REAL,
            is_loved INTEGER NOT NULL DEFAULT 0,
            artist_display TEXT NOT NULL,
            album_artist_display TEXT NOT NULL,
            genre_display TEXT NOT NULL,
            composer_display TEXT NOT NULL,
            effective_sort_title TEXT NOT NULL,
            effective_sort_album TEXT NOT NULL,
            effective_sort_artist TEXT NOT NULL,
            effective_sort_album_artist TEXT NOT NULL,
            effective_sort_composer TEXT NOT NULL
        );
        INSERT INTO schema_version(version, applied_at) VALUES (3, 1700000000);
        INSERT INTO tracks(
            id, file_path, is_offline, file_size, date_added, date_modified, is_corrupt,
            format, tag_types_json, codec_name, sample_rate, bit_depth, channels, bitrate_kbps, duration_seconds,
            is_lossless, is_hires, dynamic_range_dr, peak_to_loudness_ratio,
            artwork_width, artwork_height, has_front_cover, has_back_cover, has_booklet,
            title, artists_json, album, album_artists_json, genres_json, is_compilation, is_gapless,
            composers_json, conductors_json, performers_json, moods_json, styles_json, custom_fields_json,
            rating, play_count, skip_count, is_loved,
            artist_display, album_artist_display, genre_display, composer_display,
            effective_sort_title, effective_sort_album, effective_sort_artist, effective_sort_album_artist, effective_sort_composer
        ) VALUES (
            '\(trackID.uuidString)', '/Volumes/Music/TakeFive.flac', 0, 44000000, 1700000000, 1700000000, 0,
            'flac', '["vorbis"]', 'FLAC', 96000, 24, 2, 2800, 324.0,
            1, 1, 14, 15.5,
            0, 0, 0, 0, 0,
            'Take Five', '["Dave Brubeck Quartet"]', 'Time Out', '["Dave Brubeck Quartet"]', '["Jazz"]', 0, 0,
            '[]', '[]', '[]', '[]', '[]', '{}',
            100, 8, 0, 1,
            'Dave Brubeck Quartet', 'Dave Brubeck Quartet', 'Jazz', '',
            'Take Five', 'Time Out', 'Dave Brubeck Quartet', 'Dave Brubeck Quartet', ''
        );
        """
        var errMsg: UnsafeMutablePointer<CChar>?
        let rc = sqlite3_exec(h, v3SQL, nil, nil, &errMsg)
        if rc != SQLITE_OK {
            let msg = errMsg.map { String(cString: $0) } ?? "unknown"
            if let errMsg { sqlite3_free(errMsg) }
            sqlite3_close_v2(h)
            XCTFail("Failed to seed v3 DB: \(msg)")
            return
        }
        sqlite3_close_v2(h)

        // Open with LibraryDatabase -> runs idempotent migrations from v3 on
        XCTAssertEqual(LibraryDatabase.currentSchemaVersion, 8)
        let db = try LibraryDatabase(url: dbURL)

        var migrated = try await db.fetchTrack(id: trackID)
        XCTAssertNotNil(migrated)
        XCTAssertNil(migrated?.spectralVerdict)
        XCTAssertNil(migrated?.effectiveCutoffHz)
        XCTAssertNil(migrated?.resumePositionSeconds)
        XCTAssertNil(migrated?.albumType)

        // Persist v4 track columns via dedicated update helpers & full upsert
        try await db.updateSpectralAnalysis(trackID: trackID, verdict: SpectralVerdict.verifiedLossless.rawValue, effectiveCutoffHz: 42500.0)
        try await db.updateResumePosition(trackID: trackID, seconds: 142.75)
        try await db.updateAlbumType(trackID: trackID, albumType: "studio")

        migrated = try await db.fetchTrack(id: trackID)
        XCTAssertEqual(migrated?.spectralVerdict, SpectralVerdict.verifiedLossless.rawValue)
        XCTAssertEqual(migrated?.effectiveCutoffHz ?? 0, 42500.0, accuracy: 0.01)
        XCTAssertEqual(migrated?.resumePositionSeconds ?? 0, 142.75, accuracy: 0.01)
        XCTAssertEqual(migrated?.albumType, "studio")

        // Verify play_events table (both direct insert and recordPlay sync)
        try await db.recordPlay(trackID: trackID, completed: true, durationPlayed: 324.0)
        let eventID = try await db.insertPlayEvent(trackID: trackID, durationSeconds: 180.0, completed: false)
        XCTAssertGreaterThan(eventID, 0)
        let events = try await db.fetchPlayEvents(limit: 10)
        XCTAssertEqual(events.count, 2)
        XCTAssertTrue(events.contains(where: { $0.completed == true && $0.trackID == trackID }))
        XCTAssertTrue(events.contains(where: { $0.completed == false && $0.trackID == trackID }))

        // Verify sonic_features table roundtrip
        let vecBytes = Data([1, 2, 3, 4, 5, 6, 7, 8])
        let sonic = SonicFeaturesRecord(
            trackID: trackID,
            vector: vecBytes,
            bpm: 174.0,
            energy: 0.62,
            brightness: 0.48,
            analyzedAt: Date(timeIntervalSince1970: 1_720_000_000)
        )
        try await db.upsertSonicFeatures(sonic)
        let loadedSonic = try await db.fetchSonicFeatures(trackID: trackID)
        XCTAssertEqual(loadedSonic?.vector, vecBytes)
        XCTAssertEqual(loadedSonic?.bpm ?? 0, 174.0, accuracy: 0.001)
        XCTAssertEqual(loadedSonic?.energy ?? 0, 0.62, accuracy: 0.001)
        XCTAssertEqual(loadedSonic?.brightness ?? 0, 0.48, accuracy: 0.001)

        // Verify inbox_items table roundtrip
        let inbox = InboxItemRecord(
            filePath: "/Volumes/Inbox/NewAlbum/01.flac",
            folderPath: "/Volumes/Inbox/NewAlbum",
            detectedAt: Date(timeIntervalSince1970: 1_720_000_100),
            status: "pending",
            suggestedJSON: #"{"artist":"Miles Davis"}"#
        )
        try await db.upsertInboxItem(inbox)
        let pendingItems = try await db.fetchInboxItems(status: "pending")
        XCTAssertEqual(pendingItems.count, 1)
        XCTAssertEqual(pendingItems.first?.filePath, inbox.filePath)
        XCTAssertEqual(pendingItems.first?.suggestedJSON, #"{"artist":"Miles Davis"}"#)

        // Verify TrackRowSummary projection includes v4 columns
        let store = VirtualizedTrackStore(database: db)
        let page = try await store.fetchPage(offset: 0, limit: 10)
        XCTAssertEqual(page.count, 1)
        XCTAssertEqual(page[0].id, trackID)
        XCTAssertEqual(page[0].spectralVerdict, SpectralVerdict.verifiedLossless.rawValue)
        XCTAssertEqual(page[0].albumType, "studio")
        XCTAssertEqual(page[0].resumePositionSeconds ?? 0, 142.75, accuracy: 0.01)

        await db.close()

        // Reopen a second time to verify v4 fast-path open & idempotency
        let reopened = try LibraryDatabase(url: dbURL)
        let reopenedTrack = try await reopened.fetchTrack(id: trackID)
        XCTAssertEqual(reopenedTrack?.spectralVerdict, SpectralVerdict.verifiedLossless.rawValue)
        XCTAssertEqual(reopenedTrack?.albumType, "studio")
        await reopened.close()
    }

    func testNewRatingShowsInLoadedPagesAndReordersOnlyOnceSaved() async throws {
        let dir = try tempDirURL()
        defer { try? FileManager.default.removeItem(at: dir) }
        let db = try LibraryDatabase(url: dir.appendingPathComponent("marks.sqlite"))
        var tracks = (1...6).map { Track(filePath: "/Music/\($0).flac", title: "Song \($0)", rating: $0 * 10) }
        try await db.upsertTracks(tracks)
        let store = VirtualizedTrackStore(database: db, pageSize: 3)
        let byTitle = TrackSortSpec(field: "title")
        let byRating = TrackSortSpec(field: "rating")
        for page in 0..<2 {
            _ = try await store.prefetchPage(pageIndex: page, sort: byTitle)
            _ = try await store.prefetchPage(pageIndex: page, sort: byTitle, query: "song")
            _ = try await store.prefetchPage(pageIndex: page, sort: byTitle, query: "rating:>30")
            _ = try await store.prefetchPage(pageIndex: page, sort: byRating)
        }

        tracks[0].rating = 90
        store.updateListeningMarks(of: [tracks[0]], saved: false)
        XCTAssertEqual(store.cachedRow(at: 0, sort: byTitle)?.rating, 90)
        XCTAssertEqual(store.cachedRow(at: 0, sort: byRating)?.rating, 90, "The row keeps its place until the change is saved")

        try await db.setTracksRating(trackIDs: [tracks[0].id], rating: 90)
        store.updateListeningMarks(of: [tracks[0]], saved: true)
        XCTAssertEqual(store.cachedRow(at: 0, sort: byTitle)?.rating, 90)
        XCTAssertEqual(store.cachedRow(at: 0, sort: byTitle, query: "song")?.rating, 90)
        XCTAssertNil(store.cachedRow(at: 0, sort: byTitle, query: "rating:>30"))
        XCTAssertNil(store.cachedRow(at: 0, sort: byRating))
        let last = try await store.fetchPage(offset: 5, limit: 1, sort: byRating)
        XCTAssertEqual(last.first?.id, tracks[0].id)
    }

    /// A song gets a heart, or has played to its end, while the page on screen is still being read. The page was thrown
    /// away and nobody asked for it again: its rows stayed empty until the list was scrolled.
    func testAPageReadWhileASongIsRatedIsKept() async throws {
        let dir = try tempDirURL()
        defer { try? FileManager.default.removeItem(at: dir) }
        let database = try LibraryDatabase(url: dir.appendingPathComponent("read.sqlite"))
        let tracks = (0..<6_000).map { index -> Track in
            var track = Track(filePath: "/m/\(index).flac", title: "Song \(index)", artists: ["A"], album: "B", trackNumber: index)
            track.movement = "Movement \(index * 7_919 % 6_000)"
            return track
        }
        try await database.upsertTracks(tracks)
        let store = VirtualizedTrackStore(database: database, pageSize: 50)
        // This order has no index, so reading the page takes a moment.
        let sort = TrackSortSpec(field: "movement", ascending: true)
        let reading = Task { try await store.prefetchPage(pageIndex: 0, sort: sort) }
        try await Task.sleep(for: .milliseconds(5))
        store.updateListeningMarks(of: [tracks[0]], saved: false)
        let rows = try await reading.value
        XCTAssertEqual(rows.count, 50)
        XCTAssertEqual(store.cachedRow(at: 0, sort: sort)?.id, rows.first?.id, "The page is read, and its rows are empty")
    }

    func testVirtualizedPagingCorrectnessAndBoundedLRUAt10kTracks() async throws {
        let dir = try tempDirURL()
        defer { try? FileManager.default.removeItem(at: dir) }

        let dbURL = dir.appendingPathComponent("virtualized-10k.sqlite")
        let db = try LibraryDatabase(url: dbURL)

        let totalTracks = 2_400
        let genres = ["Jazz", "Classical", "Rock", "Electronic", "Ambient", "Folk", "Soul", "Metal"]
        let labels = ["Blue Note", "ECM Records", "Impulse!", "Warp Records"]
        let albumTypes = ["studio", "live", "ep", "compilation"]

        var batch: [Track] = []
        batch.reserveCapacity(totalTracks)
        for i in 0..<totalTracks {
            let albumIdx = i / 10
            let trackNum = (i % 10) + 1
            let isHiRes = (i % 4 == 0)
            let isLossless = isHiRes || (i % 2 == 0)
            let format: AudioFormat = isHiRes ? .flac : (isLossless ? .alac : .mp3)
            batch.append(Track(
                filePath: "/Music/Album_\(albumIdx)/T\(trackNum)_\(i).\(format.defaultFileExtension)",
                fileSize: isHiRes ? 45_000_000 : 12_000_000,
                format: format,
                codecName: format.displayName,
                sampleRate: isHiRes ? 96000 : 44100,
                bitDepth: isHiRes ? 24 : 16,
                bitrateKbps: isHiRes ? 2600 : 320,
                durationSeconds: 180.0 + Double(i % 200),
                isLossless: isLossless,
                isHiRes: isHiRes,
                dynamicRangeDR: 6 + (i % 11),
                title: String(format: "Composition %05d Part %02d", i, trackNum),
                artists: ["Ensemble \(albumIdx % 60)"],
                album: String(format: "Anthology %04d", albumIdx),
                albumArtists: ["Ensemble \(albumIdx % 60)"],
                genres: [genres[i % genres.count]],
                trackNumber: trackNum,
                discNumber: 1,
                year: 1960 + (albumIdx % 65),
                recordLabel: labels[albumIdx % labels.count],
                rating: (i % 6) * 20,
                playCount: i % 30,
                isLoved: (i % 7 == 0),
                spectralVerdict: isHiRes ? SpectralVerdict.verifiedHiRes.rawValue : SpectralVerdict.verifiedLossless.rawValue,
                effectiveCutoffHz: isHiRes ? 44000.0 : 20000.0,
                resumePositionSeconds: (i % 50 == 0) ? 45.5 : nil,
                albumType: albumTypes[albumIdx % albumTypes.count]
            ))
        }
        try await db.upsertTracks(batch)

        // Use pageSize=100, maxCachedPages=6 (max 600 rows resident) to verify strict LRU eviction
        let store = VirtualizedTrackStore(database: db, pageSize: 100, maxCachedPages: 6)

        // 1. Exact total count
        let totalCount = try await store.count()
        XCTAssertEqual(totalCount, totalTracks)

        // 2. Walk 12 distinct pages (1,200 rows) -> verify zero duplicates, zero gaps, and LRU cache strictly bounded <= 6 pages!
        var seenIDs = Set<UUID>()
        let sortAlbum = TrackSortSpec(field: "album", ascending: true)
        for pageIdx in 0..<12 {
            let page = try await store.fetchPage(offset: pageIdx * 100, limit: 100, sort: sortAlbum)
            XCTAssertEqual(page.count, 100)
            for row in page {
                XCTAssertTrue(seenIDs.insert(row.id).inserted, "Duplicate track ID across page boundary at page \(pageIdx)")
            }
            XCTAssertLessThanOrEqual(store.cachedPageCount, 6, "LRU cache exceeded maxCachedPages")
            XCTAssertLessThanOrEqual(store.residentRowCount, 600, "Resident row count exceeded maxCachedPages * pageSize")
        }
        XCTAssertEqual(seenIDs.count, 1_200)

        // Verify synchronous cachedRow(at:) hits most recently fetched page and misses evicted page 0
        XCTAssertNil(store.cachedRow(at: 0, sort: sortAlbum))
        XCTAssertNotNil(store.cachedRow(at: 11 * 100 + 10, sort: sortAlbum))

        // 3. Unaligned window fetch spanning two pages (offset=40, limit=150)
        let crossPage = try await store.fetchPage(offset: 40, limit: 150, sort: sortAlbum)
        XCTAssertEqual(crossPage.count, 150)
        XCTAssertEqual(Set(crossPage.map(\.id)).count, 150)

        // 4. Search with several pages ("Jazz": 300 hits) -> exact count, no song twice, in album order
        let jazzCount = try await store.count(matching: "Jazz")
        XCTAssertEqual(jazzCount, 300)
        var jazzIDs = Set<UUID>()
        var jazzAlbums: [String] = []
        for pageIdx in 0..<3 {
            let page = try await store.fetchPage(offset: pageIdx * 100, limit: 100, sort: sortAlbum, query: "Jazz")
            XCTAssertEqual(page.count, 100)
            XCTAssertTrue(page.allSatisfy { $0.genre.contains("Jazz") })
            jazzAlbums += page.map(\.album)
            for row in page {
                XCTAssertTrue(jazzIDs.insert(row.id).inserted, "Duplicate in broad FTS pagination at page \(pageIdx)")
            }
        }
        XCTAssertEqual(jazzIDs.count, 300)
        XCTAssertEqual(jazzAlbums, jazzAlbums.sorted { $0.localizedStandardCompare($1) == .orderedAscending })
        let jazzAnchors = try await store.alphabetIndexAnchors(sort: sortAlbum, query: "Jazz")
        XCTAssertEqual(jazzAnchors.first?.firstRowIndex, 0)
        let jazzAgg = try await store.scopeAggregateStats(query: "Jazz")
        XCTAssertEqual(jazzAgg.count, 300)

        // 5. Selective search ("Anthology 0042": 10 hits <= threshold) -> globally sorted
        let selectiveCount = try await store.count(matching: "album:\"Anthology 0042\"")
        XCTAssertEqual(selectiveCount, 10)
        let selectiveDesc = try await store.fetchPage(
            offset: 0,
            limit: 50,
            sort: TrackSortSpec(field: "title", ascending: false),
            query: "album:\"Anthology 0042\""
        )
        XCTAssertEqual(selectiveDesc.count, 10)
        XCTAssertGreaterThan(selectiveDesc[0].title, selectiveDesc[9].title)
        let selectiveAnchors = try await store.alphabetIndexAnchors(
            sort: TrackSortSpec(field: "title", ascending: false),
            query: "album:\"Anthology 0042\""
        )
        XCTAssertFalse(selectiveAnchors.isEmpty, "A search with few results has anchors as well")

        // 6. Broad search matching ALL 2,400 rows ("Composition")
        let allCompCount = try await store.count(matching: "Composition")
        XCTAssertEqual(allCompCount, totalTracks)
        let compPage = try await store.fetchPage(offset: 0, limit: 100, sort: sortAlbum, query: "Composition")
        XCTAssertEqual(compPage.count, 100)

        // 7. Invalidation clears LRU cache cleanly
        store.invalidate()
        XCTAssertEqual(store.cachedPageCount, 0)
        XCTAssertEqual(store.residentRowCount, 0)

        await db.close()
    }

    func testOrderedTrackIDsAndRowIndexResolutionAt10001ScaleIncludingOver900IDs() async throws {
        let dir = try tempDirURL()
        defer { try? FileManager.default.removeItem(at: dir) }

        let dbURL = dir.appendingPathComponent("virt-order-10001.sqlite")
        let db = try LibraryDatabase(url: dbURL)

        let totalTracks = 2_003
        let stride = 797 // coprime with prime 2,003
        var tracks: [Track] = []
        tracks.reserveCapacity(totalTracks)
        for step in 0..<totalTracks {
            let logical = (step * stride) % totalTracks
            tracks.append(Track(
                id: UUID(),
                filePath: "/Volumes/Archive/track_\(logical).flac",
                fileSize: 10_000_000,
                format: .flac,
                sampleRate: 44_100,
                bitDepth: 16,
                durationSeconds: 200,
                isLossless: true,
                title: String(format: "Piece %05d", logical),
                artists: [String(format: "Ensemble %03d", logical % 100)],
                album: String(format: "Set %04d", logical / 20),
                genres: [logical % 3 == 0 ? "Jazz" : "Classical"],
                trackNumber: (logical % 20) + 1,
                year: 1970 + (logical % 50)
            ))
        }
        try await db.upsertTracks(tracks)

        let store = VirtualizedTrackStore(database: db, pageSize: 250, maxCachedPages: 4)
        let sortDesc = TrackSortSpec(field: "title", ascending: false)

        // Fetch 1,200 consecutive on-screen rows (> 900 SQLite bind variables, > page cache capacity)
        let expected1200 = try await store.fetchPage(offset: 300, limit: 1_200, sort: sortDesc).map(\.id)
        XCTAssertEqual(expected1200.count, 1_200)

        // Evict cache completely before calling orderedTrackIDs
        store.invalidate()
        XCTAssertEqual(store.residentRowCount, 0)

        // Direct IN (...) path (12 tracks)
        let expected12 = Array(expected1200.prefix(12))
        let ordered12 = try await store.orderedTrackIDs(matching: Set(expected12), sort: sortDesc)
        XCTAssertEqual(ordered12, expected12)

        // Temp-table chunked path (600 tracks and 1,200 tracks)
        let expected600 = Array(expected1200.prefix(600))
        let ordered600 = try await store.orderedTrackIDs(matching: Set(expected600), sort: sortDesc)
        XCTAssertEqual(ordered600, expected600)

        let ordered1200 = try await store.orderedTrackIDs(matching: Set(expected1200), sort: sortDesc)
        XCTAssertEqual(ordered1200, expected1200)

        // Row-index resolution (Shift-click across uncached pages) runs direct SQLite range query without thrashing LRU cache
        store.invalidate()
        let shiftRange = IndexSet(integersIn: 300..<900)
        let fromIndexes = try await store.trackIDs(atRowIndexes: shiftRange, sort: sortDesc)
        XCTAssertEqual(fromIndexes, expected600)
        XCTAssertEqual(store.cachedPageCount, 0, "Direct range trackIDs(atRowIndexes:) must not thrash the bounded LRU page cache.")

        // Disjoint multi-range IndexSet (Cmd-click + Shift-click) resolves in ascending screen order
        var disjoint = IndexSet(integersIn: 10..<20)
        disjoint.insert(integersIn: 300..<315)
        disjoint.insert(integersIn: 1_992..<2_003)
        let partA = try await store.fetchPage(offset: 10, limit: 10, sort: sortDesc).map(\.id)
        let partB = try await store.fetchPage(offset: 300, limit: 15, sort: sortDesc).map(\.id)
        let partC = try await store.fetchPage(offset: 1_992, limit: 11, sort: sortDesc).map(\.id)
        let expectedDisjoint = partA + partB + partC
        store.invalidate()
        let resolvedDisjoint = try await store.trackIDs(atRowIndexes: disjoint, sort: sortDesc)
        XCTAssertEqual(resolvedDisjoint, expectedDisjoint)
        XCTAssertEqual(store.cachedPageCount, 0)

        // Broad FTS query ("Jazz" has ~668 hits) matches on-screen order
        let jazzScreen = try await store.fetchPage(offset: 0, limit: 600, sort: sortDesc, query: "Jazz").map(\.id)
        XCTAssertEqual(jazzScreen.count, 600)
        store.invalidate()
        let orderedJazz600 = try await store.orderedTrackIDs(matching: Set(jazzScreen), sort: sortDesc, query: "Jazz")
        XCTAssertEqual(orderedJazz600, jazzScreen)

        // Queue builder (orderedTrackIDs(query:)) must match screen order for broad FTS, selective FTS, and SQL filter!
        let jazzQueue = try await store.orderedTrackIDs(query: "Jazz", sort: sortDesc, onlineOnly: true, limit: 600)
        XCTAssertEqual(jazzQueue, jazzScreen, "Broad FTS queue order must match on-screen table order.")

        let selectiveQuery = "album:\"Set 0042\""
        let selectiveScreen = try await store.fetchPage(offset: 0, limit: 50, sort: sortDesc, query: selectiveQuery).map(\.id)
        let selectiveQueue = try await store.orderedTrackIDs(query: selectiveQuery, sort: sortDesc, onlineOnly: true)
        XCTAssertEqual(selectiveQueue, selectiveScreen, "Selective FTS queue order must match on-screen table order.")

        let sqlFilterQuery = "year:>=2010"
        let sqlFilterScreen = try await store.fetchPage(offset: 0, limit: 200, sort: sortDesc, query: sqlFilterQuery).map(\.id)
        let sqlFilterQueue = try await store.orderedTrackIDs(query: sqlFilterQuery, sort: sortDesc, onlineOnly: true, limit: 200)
        XCTAssertEqual(sqlFilterQueue, sqlFilterScreen, "Pure SQL filter queue order must match on-screen table order.")

        await db.close()
    }

    func testSelectionQueueAndCountAgreeWithTheScreen() async throws {
        let dir = try tempDirURL()
        defer { try? FileManager.default.removeItem(at: dir) }

        let dbURL = dir.appendingPathComponent("tie-and-broad-fts.sqlite")
        let db = try LibraryDatabase(url: dbURL)

        let fixedDate = Date(timeIntervalSince1970: 1_700_000_000)
        var tracks: [Track] = []
        // Seed 1,200 tracks with identical Format, Genre, Year, Date Added, and Rating so sort keys tie completely!
        // Include a "Jazzy" track whose title contains "Jazz" as a substring (matched by Swift substring check,
        // NOT by exact FTS5 token `jazz` when broad FTS triggers!).
        for i in 0..<1_200 {
            tracks.append(Track(
                id: UUID(),
                filePath: "/Music/Tie/track_\(i).flac",
                fileSize: 10_000_000,
                dateAdded: fixedDate,
                dateModified: fixedDate,
                format: .flac,
                sampleRate: 44_100,
                bitDepth: 16,
                durationSeconds: 200,
                isLossless: true,
                title: "SameTitle",
                artists: ["SameArtist"],
                album: "SameAlbum",
                albumArtists: ["SameArtist"],
                genres: ["Jazz"],
                trackNumber: 1,
                discNumber: 1,
                year: 2000,
                rating: 80
            ))
        }
        let jazzySubstringTrack = Track(
            id: UUID(),
            filePath: "/Music/Tie/jazzy_only.flac",
            fileSize: 10_000_000,
            dateAdded: fixedDate,
            dateModified: fixedDate,
            format: .flac,
            sampleRate: 44_100,
            bitDepth: 16,
            durationSeconds: 200,
            isLossless: true,
            title: "Jazzy Vibes",
            artists: ["Fusion Band"],
            album: "Smooth",
            albumArtists: ["Fusion Band"],
            genres: ["Fusion"],
            trackNumber: 1,
            discNumber: 1,
            year: 2000,
            rating: 80
        )
        tracks.append(jazzySubstringTrack)
        try await db.upsertTracks(tracks)

        let store = VirtualizedTrackStore(database: db, pageSize: 250, maxCachedPages: 4)

        // Bug #3: Exact-fallback query (negation `-nonexistent`) with tied sort fields must produce identical
        // order across screen (`fetchPage`), selection (`orderedTrackIDs(matching:)`), and queue (`orderedTrackIDs(query:)`).
        let exactFallbackQuery = "-nonexistent"
        for field in ["format", "genre", "year", "dateAdded", "rating"] {
            let sort = TrackSortSpec(field: field, ascending: true)
            store.invalidate()
            let screenIDs = try await store.fetchPage(offset: 0, limit: 100, sort: sort, query: exactFallbackQuery).map(\.id)
            XCTAssertEqual(screenIDs.count, 100)
            let selectionIDs = try await store.orderedTrackIDs(matching: Set(screenIDs), sort: sort, query: exactFallbackQuery)
            XCTAssertEqual(selectionIDs, screenIDs, "Exact-fallback selection tie-break mismatch for sort field '\(field)'.")
            let queueIDs = try await store.orderedTrackIDs(query: exactFallbackQuery, sort: sort, onlineOnly: true, limit: 100)
            XCTAssertEqual(queueIDs, screenIDs, "Exact-fallback queue tie-break mismatch for sort field '\(field)'.")
        }

        // A search finds words that begin with the text, however many songs match. The count, the rows, the selection and
        // the queue agree, so the list has no blank rows at its end.
        store.invalidate()
        let titleDown = TrackSortSpec(field: "title", ascending: false)
        let count = try await store.count(matching: "Jazz")
        XCTAssertEqual(count, 1_201)
        let first = try await store.fetchPage(offset: 0, limit: 250, sort: titleDown, query: "Jazz").map(\.id)
        XCTAssertEqual(first.count, 250)
        let last = try await store.fetchPage(offset: 1_200, limit: 250, sort: titleDown, query: "Jazz").map(\.id)
        XCTAssertEqual(last, [jazzySubstringTrack.id])
        let selected = try await store.orderedTrackIDs(matching: Set(first.prefix(20) + last), sort: titleDown, query: "Jazz")
        XCTAssertEqual(selected, first.prefix(20) + last)
        let queue = try await store.orderedTrackIDs(query: "Jazz", sort: titleDown, onlineOnly: true)
        XCTAssertEqual(queue.count, 1_201)
        XCTAssertEqual(Array(queue.prefix(250)), first)

        await db.close()
    }
}

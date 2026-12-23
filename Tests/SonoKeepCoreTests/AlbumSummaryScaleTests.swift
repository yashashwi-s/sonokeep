import Darwin
import Foundation
import SQLite3
import XCTest
@testable import SonoKeepCore

final class AlbumSummaryScaleTests: XCTestCase {
    private var tempDir: URL!

    override func setUp() async throws {
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("SonoKeepAlbumScale-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        if let tempDir {
            try? FileManager.default.removeItem(at: tempDir)
        }
    }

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

    /// Memory this process alone has to keep. Leaves out the database file SQLite maps, which the system can drop at any time
    /// and counts differently on every Mac.
    private func currentOwnMemoryMB() -> Double {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let status = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        return status == KERN_SUCCESS ? Double(info.phys_footprint) / 1_048_576 : 0
    }

    /// High-speed bulk SQLite insert helper for seeding 50,000–200,000 tracks in seconds for realistic scale benchmarking.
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
        sqlite3_busy_timeout(h, 5_000)

        // Register MAC_LOCALIZED collation on raw handle so indexed inserts succeed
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
        XCTAssertEqual(sqlite3_exec(h, "COMMIT; ANALYZE;", nil, nil, nil), SQLITE_OK)
    }

    // MARK: - 1. Functional Accuracy: Grouping, Filtering, Sorting, Search, Pagination & Track Lookup

    func testFetchAlbumSummariesFilteringSortingSearchAndFetchTracksForAlbum() async throws {
        let db = try LibraryDatabase.inMemory()
        defer { Task { await db.close() } }

        let srcA = LibrarySource(name: "Main", rootPath: "/Music/Main")
        let srcB = LibrarySource(name: "External", rootPath: "/Volumes/Ext")
        try await db.upsertSource(srcA)
        try await db.upsertSource(srcB)

        let tracks: [Track] = [
            // Album 1: Hi-Res Studio (2 tracks, disc 1)
            Track(
                sourceID: srcA.id, filePath: "/Music/Main/k1.flac", dateAdded: Date(timeIntervalSince1970: 100),
                format: .flac, sampleRate: 96_000, bitDepth: 24, durationSeconds: 300, isLossless: true, isHiRes: true,
                artworkHash: "art-kob", title: "So What", artists: ["Miles Davis"], album: "Kind of Blue",
                albumArtists: ["Miles Davis"], genres: ["Jazz"], trackNumber: 1, discNumber: 1, year: 1959, albumType: "studio"
            ),
            Track(
                sourceID: srcA.id, filePath: "/Music/Main/k2.flac", dateAdded: Date(timeIntervalSince1970: 105),
                format: .flac, sampleRate: 96_000, bitDepth: 24, durationSeconds: 250, isLossless: true, isHiRes: true,
                artworkHash: "art-kob", title: "Freddie Freeloader", artists: ["Miles Davis"], album: "Kind of Blue",
                albumArtists: ["Miles Davis"], genres: ["Jazz"], trackNumber: 2, discNumber: 1, year: 1959, albumType: "studio"
            ),
            // Album 2: Lossy Live album (1 track)
            Track(
                sourceID: srcB.id, filePath: "/Volumes/Ext/l1.mp3", dateAdded: Date(timeIntervalSince1970: 500),
                format: .mp3, sampleRate: 44_100, bitDepth: 16, bitrateKbps: 320, durationSeconds: 420, isLossless: false, isHiRes: false,
                artworkHash: "art-live", title: "Live Track", artists: ["Bill Evans"], album: "Sunday at the Village Vanguard",
                albumArtists: ["Bill Evans"], genres: ["Jazz"], trackNumber: 1, discNumber: 1, year: 1961, albumType: "live"
            ),
            // Album 3: Compilation (2 tracks with different artists -> grouped under Various Artists)
            Track(
                sourceID: srcA.id, filePath: "/Music/Main/c1.flac", dateAdded: Date(timeIntervalSince1970: 300),
                format: .flac, sampleRate: 44_100, bitDepth: 16, durationSeconds: 180, isLossless: true, isHiRes: false,
                artworkHash: "art-comp", title: "Song A", artists: ["Artist One"], album: "Blue Note Essentials",
                albumArtists: ["Artist One"], genres: ["Jazz"], trackNumber: 1, discNumber: 1, year: 2005, isCompilation: true
            ),
            Track(
                sourceID: srcA.id, filePath: "/Music/Main/c2.flac", dateAdded: Date(timeIntervalSince1970: 301),
                format: .flac, sampleRate: 44_100, bitDepth: 16, durationSeconds: 200, isLossless: true, isHiRes: false,
                artworkHash: "art-comp", title: "Song B", artists: ["Artist Two"], album: "Blue Note Essentials",
                albumArtists: ["Artist Two"], genres: ["Jazz"], trackNumber: 2, discNumber: 1, year: 2005, isCompilation: true
            ),
            // Album 4: Offline track (excluded by default)
            Track(
                sourceID: srcB.id, filePath: "/Volumes/Ext/off.flac", isOffline: true, dateAdded: Date(timeIntervalSince1970: 900),
                format: .flac, sampleRate: 44_100, bitDepth: 16, durationSeconds: 150, isLossless: true,
                title: "Offline Song", artists: ["Offline Artist"], album: "Offline Album", albumArtists: ["Offline Artist"], year: 2022
            )
        ]
        try await db.upsertTracks(tracks)

        // Default online summaries: 3 albums (Kind of Blue, Sunday at the Village Vanguard, Blue Note Essentials)
        let allOnline = try await db.fetchAlbumSummaries()
        XCTAssertEqual(allOnline.count, 3)

        let kob = try XCTUnwrap(allOnline.first(where: { $0.album == "Kind of Blue" }))
        XCTAssertEqual(kob.albumArtist, "Miles Davis")
        XCTAssertEqual(kob.trackCount, 2)
        XCTAssertEqual(kob.totalDuration, 550.0, accuracy: 0.01)
        XCTAssertEqual(kob.year, 1959)
        XCTAssertEqual(kob.artworkHash, "art-kob")
        XCTAssertTrue(kob.isLossless)
        XCTAssertTrue(kob.isHiRes)
        XCTAssertEqual(kob.maxSampleRate, 96_000)
        XCTAssertEqual(kob.maxBitDepth, 24)
        XCTAssertEqual(kob.releaseType, "studio")

        let comp = try XCTUnwrap(allOnline.first(where: { $0.album == "Blue Note Essentials" }))
        XCTAssertEqual(comp.albumArtist, "Various Artists")
        XCTAssertEqual(comp.trackCount, 2)
        XCTAssertEqual(comp.releaseType, "compilation")

        // Include offline -> 4 albums
        let withOffline = try await db.fetchAlbumSummaries(filter: AlbumQueryFilter(includeOffline: true))
        XCTAssertEqual(withOffline.count, 4)

        // Filter by Hi-Res
        let hiRes = try await db.fetchAlbumSummaries(filter: .hiRes)
        XCTAssertEqual(hiRes.map(\.album), ["Kind of Blue"])

        // Filter by Lossless
        let lossless = try await db.fetchAlbumSummaries(filter: .lossless)
        XCTAssertEqual(Set(lossless.map(\.album)), ["Kind of Blue", "Blue Note Essentials"])

        // Filter by releaseType = live
        let live = try await db.fetchAlbumSummaries(filter: AlbumQueryFilter(releaseType: "live"))
        XCTAssertEqual(live.map(\.album), ["Sunday at the Village Vanguard"])

        // Search
        let searched = try await db.fetchAlbumSummaries(search: "Vanguard")
        XCTAssertEqual(searched.map(\.album), ["Sunday at the Village Vanguard"])

        // Sort by yearNewest + pagination
        let byYearDesc = try await db.fetchAlbumSummaries(sort: .yearNewest, limit: 2, offset: 0)
        XCTAssertEqual(byYearDesc.map(\.album), ["Blue Note Essentials", "Sunday at the Village Vanguard"])

        // fetchTracksForAlbum (standard album & compilation)
        let kobTracks = try await db.fetchTracksForAlbum(album: "Kind of Blue", albumArtist: "Miles Davis")
        XCTAssertEqual(kobTracks.map(\.title), ["So What", "Freddie Freeloader"])

        let compTracks = try await db.fetchTracksForAlbum(album: "Blue Note Essentials", albumArtist: "Various Artists")
        XCTAssertEqual(compTracks.map(\.title), ["Song A", "Song B"])
    }

    private func shouldRunScaleBenchmark() -> Bool {
        if ProcessInfo.processInfo.environment["SONOKEEP_RUN_SCALE_BENCHMARKS"] == "1" {
            return true
        }
        return ProcessInfo.processInfo.arguments.contains { arg in
            arg.contains("testAlbumSummaryScale50kAnd200k") || arg.contains("50kAnd200k")
        }
    }

    // MARK: - 2. Always-On Fast Bulk SQLite Grouping, Pagination, Filter & Lookup

    func testAlbumSummaryBulkScalePaginationSearchAndLookupFast() async throws {
        let dbURL = tempDir.appendingPathComponent("Scale1k.sqlite")
        do {
            let initDB = try LibraryDatabase(url: dbURL)
            await initDB.close()
        }

        // 1,000 tracks (100 albums x 10 tracks)
        try bulkSeedTracks(dbURL: dbURL, albumStartIndex: 0, albumCount: 100, tracksPerAlbum: 10)
        let db = try LibraryDatabase(url: dbURL)
        defer { Task { await db.close() } }

        let totalTracks = try await db.fetchTrackCount()
        XCTAssertEqual(totalTracks, 1_000)

        let allAlbums = try await db.fetchAlbumSummaries(sort: .albumArtist)
        XCTAssertEqual(allAlbums.count, 100)

        let page25 = try await db.fetchAlbumSummaries(sort: .yearNewest, limit: 25, offset: 10)
        XCTAssertEqual(page25.count, 25)

        let hiRes = try await db.fetchAlbumSummaries(filter: .hiRes, sort: .albumTitle, limit: 100, offset: 0)
        XCTAssertEqual(hiRes.count, 20) // every 5th album

        let searched = try await db.fetchAlbumSummaries(sort: .albumTitle, search: "Album 0009")
        XCTAssertEqual(searched.count, 10) // Album 00090 .. Album 00099

        let oneAlbum = try await db.fetchTracksForAlbum(album: "Album 00050", albumArtist: "Artist 0050")
        XCTAssertEqual(oneAlbum.count, 10)
    }

    // MARK: - 3. 50,000 & 200,000 Track Scale Benchmark (< 500 ms at 200k + Bounded RSS)

    func testAlbumSummaryScale50kAnd200kTracksBenchmark() async throws {
        try XCTSkipUnless(
            shouldRunScaleBenchmark(),
            "Skipping heavy 50k/200k album summary benchmark unless explicitly invoked with --filter testAlbumSummaryScale50kAnd200kTracksBenchmark or SONOKEEP_RUN_SCALE_BENCHMARKS=1"
        )
        let dbURL = tempDir.appendingPathComponent("Scale200k.sqlite")
        // Initialize schema v5 cleanly, then close before bulk raw SQLite seed
        do {
            let initDB = try LibraryDatabase(url: dbURL)
            await initDB.close()
        }

        // --- Stage A: 50,000 tracks (5,000 albums x 10 tracks) ---
        try bulkSeedTracks(dbURL: dbURL, albumStartIndex: 0, albumCount: 5_000, tracksPerAlbum: 10)
        do {
            let db50k = try LibraryDatabase(url: dbURL)

            let count50k = try await db50k.fetchTrackCount()
            XCTAssertEqual(count50k, 50_000)
            let rssBefore50k = currentResidentMemoryMB()

            let t0 = CFAbsoluteTimeGetCurrent()
            let albums50k = try await db50k.fetchAlbumSummaries(sort: .albumArtist)
            let elapsed50kAllMs = (CFAbsoluteTimeGetCurrent() - t0) * 1000.0

            let t1 = CFAbsoluteTimeGetCurrent()
            let page50k = try await db50k.fetchAlbumSummaries(sort: .yearNewest, limit: 100, offset: 0)
            let elapsed50kPageMs = (CFAbsoluteTimeGetCurrent() - t1) * 1000.0

            let t2 = CFAbsoluteTimeGetCurrent()
            let oneAlbum50k = try await db50k.fetchTracksForAlbum(album: "Album 02500", albumArtist: "Artist 0500")
            let elapsed50kTracksMs = (CFAbsoluteTimeGetCurrent() - t2) * 1000.0

            let rssAfter50k = currentResidentMemoryMB()
            print(String(
                format: "[BENCH-50K] albums=%d all=%.1fms page100=%.1fms fetchAlbumTracks=%.2fms rss=%.1fMB (delta=+%.1fMB)",
                albums50k.count, elapsed50kAllMs, elapsed50kPageMs, elapsed50kTracksMs, rssAfter50k, rssAfter50k - rssBefore50k
            ))

            XCTAssertEqual(albums50k.count, 5_000)
            XCTAssertEqual(page50k.count, 100)
            XCTAssertEqual(oneAlbum50k.count, 10)
            let isCI = ProcessInfo.processInfo.environment["CI"] != nil
            XCTAssertLessThan(elapsed50kAllMs, isCI ? 1500.0 : 500.0, "50k fetchAlbumSummaries must stay fast")
            XCTAssertLessThan(elapsed50kTracksMs, isCI ? 150.0 : 25.0, "Indexed fetchTracksForAlbum at 50k must stay fast")
            await db50k.close()
        }

        // --- Stage B: Extend to 200,000 tracks (20,000 albums x 10 tracks) ---
        try bulkSeedTracks(dbURL: dbURL, albumStartIndex: 5_000, albumCount: 15_000, tracksPerAlbum: 10)
        do {
            let ownMemoryBefore200k = currentOwnMemoryMB()
            let db200k = try LibraryDatabase(url: dbURL)

            let count200k = try await db200k.fetchTrackCount()
            XCTAssertEqual(count200k, 200_000)

            // Warm SQLite mmap page cache once, then measure query latency and heap RSS growth
            _ = try await db200k.fetchAlbumSummaries(limit: 50, offset: 0)
            let rssAfterWarmup200k = currentResidentMemoryMB()

            let tAll = CFAbsoluteTimeGetCurrent()
            let albums200k = try await db200k.fetchAlbumSummaries(sort: .albumArtist)
            let elapsed200kAllMs = (CFAbsoluteTimeGetCurrent() - tAll) * 1000.0

            let tPage = CFAbsoluteTimeGetCurrent()
            let page200k = try await db200k.fetchAlbumSummaries(sort: .yearNewest, limit: 100, offset: 0)
            let elapsed200kPageMs = (CFAbsoluteTimeGetCurrent() - tPage) * 1000.0

            let tHiRes = CFAbsoluteTimeGetCurrent()
            let hiRes200k = try await db200k.fetchAlbumSummaries(filter: .hiRes, sort: .albumTitle, limit: 100, offset: 0)
            let elapsed200kHiResMs = (CFAbsoluteTimeGetCurrent() - tHiRes) * 1000.0

            let tSearch = CFAbsoluteTimeGetCurrent()
            let search200k = try await db200k.fetchAlbumSummaries(sort: .albumTitle, search: "Album 1999")
            let elapsed200kSearchMs = (CFAbsoluteTimeGetCurrent() - tSearch) * 1000.0

            let tAlbumTracks = CFAbsoluteTimeGetCurrent()
            let oneAlbum200k = try await db200k.fetchTracksForAlbum(album: "Album 15000", albumArtist: "Artist 1000")
            let elapsed200kTracksMs = (CFAbsoluteTimeGetCurrent() - tAlbumTracks) * 1000.0

            let rssAfter200k = currentResidentMemoryMB()
            let rssQueryDelta200k = max(0, rssAfter200k - rssAfterWarmup200k)
            let ownMemoryGrowth200k = currentOwnMemoryMB() - ownMemoryBefore200k
            print(String(
                format: "[BENCH-200K] albums=%d all=%.1fms page100=%.1fms hiResPage=%.1fms search=%.1fms fetchAlbumTracks=%.2fms rss=%.1fMB (queryDelta=+%.1fMB) ownMemory=%.1fMB (growth=%.1fMB)",
                albums200k.count, elapsed200kAllMs, elapsed200kPageMs, elapsed200kHiResMs, elapsed200kSearchMs, elapsed200kTracksMs, rssAfter200k, rssQueryDelta200k,
                ownMemoryBefore200k + ownMemoryGrowth200k, ownMemoryGrowth200k
            ))

            XCTAssertEqual(albums200k.count, 20_000)
            XCTAssertEqual(page200k.count, 100)
            XCTAssertEqual(hiRes200k.count, 100)
            XCTAssertEqual(search200k.count, 10)
            XCTAssertEqual(oneAlbum200k.count, 10)
            let isCI = ProcessInfo.processInfo.environment["CI"] != nil
            XCTAssertLessThan(elapsed200kAllMs, isCI ? 3000.0 : 500.0, "200k fetchAlbumSummaries must stay fast")
            XCTAssertLessThan(elapsed200kPageMs, isCI ? 3000.0 : 500.0, "200k paginated fetchAlbumSummaries must stay fast")
            XCTAssertLessThan(elapsed200kTracksMs, isCI ? 150.0 : 25.0, "Indexed fetchTracksForAlbum at 200k must stay fast")
            XCTAssertLessThan(rssQueryDelta200k, 64.0, "200k album summary query heap RSS growth must remain bounded")
            // The total also holds whatever earlier tests in this process left behind, so only the growth says something.
            XCTAssertLessThan(ownMemoryGrowth200k, 64.0, "Opening and querying 200k tracks must not need much memory of its own")
            await db200k.close()
        }
    }
}

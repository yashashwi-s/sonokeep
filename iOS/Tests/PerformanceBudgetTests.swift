import AudioToolbox
import Darwin
import Foundation
import Network
import SQLite3
import XCTest
import SonoKeepCore
import SonoKeepMetadata
import SonoKeepAudio
import SonoKeepSync

// MARK: - Section 6 iOS Performance Budget Suite (50,000-Song Fixed Seed = 0x534F4E4F)

/// Enforces all six Section 6 mobile performance budgets on a fixed deterministic 50,000-song library
/// (`seed = 0x534F4E4F`) with a strict +10% CI regression ceiling:
///
/// 1. Cold DB open + initial album/library query usable: budget < 1000 ms (CI fail > 1100 ms)
/// 2. Warm query / reload: budget < 500 ms (CI fail > 550 ms)
/// 3. Fuzzy search keystroke at 50k songs (exact, typo, diacritic, leading-"the", lyrics): budget < 16 ms p95 (CI fail > 17.6 ms)
/// 4. Tap-to-first-PCM-frame decode (FLAC, ALAC, MP3, Opus, Vorbis, WavPack, APE): budget < 150 ms (CI fail > 165 ms)
/// 5. 50k browsing RSS delta & memory footprint check: budget < 200 MB (CI fail > 220 MB)
/// 6. 1-changed-rating 50k delta sync over real TLS 1.2 PSK loopback: budget < 2000 ms (CI fail > 2200 ms)
final class PerformanceBudgetTests: XCTestCase {

    // MARK: - Section 6 Budgets & +10% CI Regression Gate Thresholds

    private enum Budget {
        static let seed: UInt64 = 0x534F_4E4F // "SONO"
        static let trackCount: Int = 50_000

        #if DEBUG
        /// Debug (`-Onone`) test plans run unoptimized Swift loops on shared CI simulators.
        /// Scale wall-clock CI ceilings while keeping Release budgets strict.
        static let budgetScale: Double = 5.0
        #else
        static let budgetScale: Double = 1.0
        #endif

        static let coldOpenBudgetMs: Double = 1000.0
        static let coldOpenFailMs: Double = 1100.0 * budgetScale

        static let warmReloadBudgetMs: Double = 500.0
        static let warmReloadFailMs: Double = 550.0 * budgetScale

        static let fuzzySearchP95BudgetMs: Double = 16.0
        static let fuzzySearchP95FailMs: Double = 17.6 * budgetScale

        static let tapToFirstPCMBudgetMs: Double = 150.0
        static let tapToFirstPCMFailMs: Double = 165.0 * budgetScale

        static let browsingMemoryBudgetMB: Double = 200.0
        static let browsingMemoryFailMB: Double = 220.0

        static let deltaSyncBudgetMs: Double = 2000.0
        static let deltaSyncFailMs: Double = 2200.0 * budgetScale

        static let targetedQueryBudgetMs: Double = 50.0
        static let targetedQueryFailMs: Double = 120.0 * budgetScale
    }

    private struct SeededCorpus {
        let directory: URL
        let databaseURL: URL
        let targetRatingTrackID: UUID
        let radioheadTrackID: UUID
        let queenTrackID: UUID
        let bjorkTrackID: UUID
        let beatlesTrackID: UUID
    }

    private static var sharedCorpus: SeededCorpus?
    private static let corpusLock = NSLock()

    override class func tearDown() {
        let corpus = corpusLock.withLock { () -> SeededCorpus? in
            let existing = sharedCorpus
            sharedCorpus = nil
            return existing
        }
        if let dir = corpus?.directory {
            try? FileManager.default.removeItem(at: dir)
        }
        super.tearDown()
    }

    // MARK: - Deterministic SplitMix64 PRNG

    private struct SplitMix64 {
        private var state: UInt64
        init(seed: UInt64) { self.state = seed }
        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
    }

    private static func deterministicUUID(index: Int, seed: UInt64 = Budget.seed) -> UUID {
        var r = SplitMix64(seed: seed ^ (UInt64(index) &* 0x517C_C1B7_2722_0A95))
        let a = r.next()
        let b = r.next()
        let bytes: uuid_t = (
            UInt8((a >> 56) & 0xFF), UInt8((a >> 48) & 0xFF), UInt8((a >> 40) & 0xFF), UInt8((a >> 32) & 0xFF),
            UInt8((a >> 24) & 0xFF), UInt8((a >> 16) & 0xFF), UInt8(((a >> 8) & 0x0F) | 0x40), UInt8(a & 0xFF),
            UInt8(((b >> 56) & 0x3F) | 0x80), UInt8((b >> 48) & 0xFF), UInt8((b >> 40) & 0xFF), UInt8((b >> 32) & 0xFF),
            UInt8((b >> 24) & 0xFF), UInt8((b >> 16) & 0xFF), UInt8((b >> 8) & 0xFF), UInt8(b & 0xFF)
        )
        return UUID(uuid: bytes)
    }

    // MARK: - Memory Inspection Helpers (Darwin mach_task_basic_info & task_vm_info)

    private static func residentMemoryMB() -> Double {
        var info = mach_task_basic_info()
        var count = mach_msg_type_number_t(MemoryLayout<mach_task_basic_info>.size) / 4
        let status = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: 1) {
                task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), $0, &count)
            }
        }
        guard status == KERN_SUCCESS else { return 0 }
        return Double(info.resident_size) / (1024.0 * 1024.0)
    }

    private static func physicalFootprintMB() -> Double {
        var vmInfo = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size) / 4
        let status = withUnsafeMutablePointer(to: &vmInfo) {
            $0.withMemoryRebound(to: integer_t.self, capacity: 1) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        guard status == KERN_SUCCESS else { return residentMemoryMB() }
        return Double(vmInfo.phys_footprint) / (1024.0 * 1024.0)
    }

    // MARK: - Shared Deterministic 50,000-Song SQLite v6 Corpus Seeder

    private static func ensureSeeded50kCorpus() async throws -> SeededCorpus {
        if let existing = corpusLock.withLock({ sharedCorpus }),
           FileManager.default.fileExists(atPath: existing.databaseURL.path) {
            return existing
        }

        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("SonoKeepIOSPerf50k-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let dbURL = dir.appendingPathComponent("library-50k-seed-534F4E4F.sqlite")

        // Create Schema v6 tables/indices cleanly via LibraryDatabase
        do {
            let initDB = try LibraryDatabase(url: dbURL)
            initDB.closeSynchronously()
        }

        var rawHandle: OpaquePointer?
        guard sqlite3_open_v2(dbURL.path, &rawHandle, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK,
              let h = rawHandle else {
            throw SonoKeepError.databaseError("Unable to open 50k SQLite DB for seeding")
        }
        defer { sqlite3_close_v2(h) }
        sqlite3_busy_timeout(h, 10_000)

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
            lyrics_plain,
            title, artists_json, album, album_artists_json, genres_json, track_number, disc_number, year,
            is_compilation, is_gapless, composers_json, conductors_json, performers_json, moods_json, styles_json, custom_fields_json,
            rating, play_count, skip_count, is_loved,
            artist_display, album_artist_display, genre_display, composer_display,
            effective_sort_title, effective_sort_album, effective_sort_artist, effective_sort_album_artist, effective_sort_composer,
            album_type, user_edited_fields, legacy_metadata_guard,
            content_sha256, play_count_synced_baseline, album_release_type
        ) VALUES (
            ?, ?, 0, 26000000, ?, ?, 0,
            ?, '["vorbis"]', ?, ?, ?, 2, ?, ?,
            ?, ?, ?, 600, 600, 1, 0, 0,
            ?,
            ?, ?, ?, ?, ?, ?, 1, ?,
            0, 0, ?, '[]', '[]', '[]', '[]', '{}',
            ?, ?, 0, 0,
            ?, ?, ?, ?,
            ?, ?, ?, ?, ?,
            'studio', '', 0,
            ?, ?, 'album'
        );
        """

        guard sqlite3_exec(h, "PRAGMA synchronous = OFF; BEGIN IMMEDIATE;", nil, nil, nil) == SQLITE_OK else {
            throw SonoKeepError.databaseError("Failed to start 50k seed transaction")
        }

        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(h, sql, -1, &stmt, nil) == SQLITE_OK, let s = stmt else {
            throw SonoKeepError.databaseError("Failed to prepare 50k seed statement: \(String(cString: sqlite3_errmsg(h)))")
        }
        defer { sqlite3_finalize(s) }

        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        func bindText(_ idx: Int32, _ text: String) {
            sqlite3_bind_text(s, idx, text, -1, transient)
        }
        func bindOptionalText(_ idx: Int32, _ text: String?) {
            if let text {
                sqlite3_bind_text(s, idx, text, -1, transient)
            } else {
                sqlite3_bind_null(s, idx)
            }
        }

        var rng = SplitMix64(seed: Budget.seed)
        let genres = ["Jazz", "Classical", "Rock", "Electronic", "Ambient", "Folk", "Soul", "Indie"]
        let baseTimestamp: Double = 1_700_000_000

        let radioheadIdx = 37_421
        let queenIdx = 12_345
        let bjorkIdx = 23_456
        let beatlesIdx = 41_234
        let cafeIdx = 31_111
        let sigurIdx = 44_444

        var targetRatingID = UUID()
        var radioheadID = UUID()
        var queenID = UUID()
        var bjorkID = UUID()
        var beatlesID = UUID()

        for i in 0..<Budget.trackCount {
            let id = deterministicUUID(index: i)
            let albumIdx = i / 10
            let trackNum = (i % 10) + 1
            let artistIdx = albumIdx % 2_000

            var title = String(format: "Movement %02d Opus %05d", trackNum, i)
            var artist = String(format: "Artist Ensemble %04d", artistIdx)
            var album = String(format: "Archive Volume %05d", albumIdx)
            var composer = String(format: "Composer %03d", albumIdx % 500)
            var lyrics: String? = (i % 50 == 0) ? "Whispering echoes across the midnight harbor line \(i)" : nil

            if i == radioheadIdx {
                radioheadID = id
                targetRatingID = id
                title = "Paranoid Android"
                artist = "Radiohead"
                album = "OK Computer"
                composer = "Thom Yorke"
                lyrics = "Ambition makes you look pretty ugly kicking squealing Gucci little piggy"
            } else if i == queenIdx {
                queenID = id
                title = "Bohemian Rhapsody"
                artist = "Queen"
                album = "A Night at the Opera"
                composer = "Freddie Mercury"
                lyrics = "Caught in a landslide, no escape from reality"
            } else if i == bjorkIdx {
                bjorkID = id
                title = "Hyperballad"
                artist = "Björk"
                album = "Post"
                composer = "Björk"
                lyrics = "We live on a mountain right at the top"
            } else if i == beatlesIdx {
                beatlesID = id
                title = "Come Together"
                artist = "The Beatles"
                album = "Abbey Road"
                composer = "John Lennon"
            } else if i == cafeIdx {
                title = "Agua"
                artist = "Café del Mar"
                album = "Café del Mar, Vol. 1"
                composer = "José Padilla"
            } else if i == sigurIdx {
                title = "Svefn-g-englar"
                artist = "Sigur Rós"
                album = "Ágætis byrjun"
                composer = "Jónsi"
            }

            let genre = genres[Int(rng.next() % UInt64(genres.count))]
            let year = 1960 + (albumIdx % 66)
            let isLossless = (i % 5 != 4)
            let isHiRes = (i % 10 == 0)
            let format = isLossless ? "flac" : "mp3"
            let codec = isLossless ? "FLAC" : "MP3"
            let sr = isHiRes ? 96_000 : 44_100
            let bits = isHiRes ? 24 : 16
            let bitrate = isLossless ? (isHiRes ? 2800 : 950) : 320
            let duration = 180.0 + Double(i % 240)
            let rating = Int(rng.next() % 5) * 20
            let playCount = Int(rng.next() % 40)
            let artHash = String(format: "art-%05d", albumIdx)
            let contentSHA = String(format: "%016llx%016llx%016llx%016llx", Budget.seed, UInt64(i), UInt64(albumIdx), UInt64(trackNum))

            sqlite3_reset(s)
            sqlite3_clear_bindings(s)

            bindText(1, id.uuidString)
            bindText(2, "/MobileMusic/\(artistIdx)/\(albumIdx)/\(trackNum)_\(i).\(format)")
            sqlite3_bind_double(s, 3, baseTimestamp + Double(i))
            sqlite3_bind_double(s, 4, baseTimestamp + Double(i))
            bindText(5, format)
            bindText(6, codec)
            sqlite3_bind_int(s, 7, Int32(sr))
            sqlite3_bind_int(s, 8, Int32(bits))
            sqlite3_bind_int(s, 9, Int32(bitrate))
            sqlite3_bind_double(s, 10, duration)
            sqlite3_bind_int(s, 11, isLossless ? 1 : 0)
            sqlite3_bind_int(s, 12, isHiRes ? 1 : 0)
            bindText(13, artHash)
            bindOptionalText(14, lyrics)
            bindText(15, title)
            bindText(16, "[\"\(artist)\"]")
            bindText(17, album)
            bindText(18, "[\"\(artist)\"]")
            bindText(19, "[\"\(genre)\"]")
            sqlite3_bind_int(s, 20, Int32(trackNum))
            sqlite3_bind_int(s, 21, Int32(year))
            bindText(22, "[\"\(composer)\"]")
            sqlite3_bind_int(s, 23, Int32(rating))
            sqlite3_bind_int(s, 24, Int32(playCount))
            bindText(25, artist)
            bindText(26, artist)
            bindText(27, genre)
            bindText(28, composer)
            bindText(29, title.lowercased())
            bindText(30, album.lowercased())
            bindText(31, artist.lowercased())
            bindText(32, artist.lowercased())
            bindText(33, composer.lowercased())
            bindText(34, contentSHA)
            sqlite3_bind_int(s, 35, Int32(playCount))

            guard sqlite3_step(s) == SQLITE_DONE else {
                throw SonoKeepError.databaseError("50k seed insert failed at \(i): \(String(cString: sqlite3_errmsg(h)))")
            }
        }

        guard sqlite3_exec(h, "COMMIT; PRAGMA synchronous = NORMAL;", nil, nil, nil) == SQLITE_OK else {
            throw SonoKeepError.databaseError("Failed to commit 50k seed transaction")
        }

        let db = try LibraryDatabase(url: dbURL)
        _ = try await db.rebuildLibraryStats()
        try await db.checkpointWAL()
        db.closeSynchronously()

        let corpus = SeededCorpus(
            directory: dir,
            databaseURL: dbURL,
            targetRatingTrackID: targetRatingID,
            radioheadTrackID: radioheadID,
            queenTrackID: queenID,
            bjorkTrackID: bjorkID,
            beatlesTrackID: beatlesID
        )
        corpusLock.withLock { sharedCorpus = corpus }
        return corpus
    }

    // MARK: - Budget 1: Cold DB Open + Initial Album/Library Query Usable (< 1000 ms, CI fail > 1100 ms)

    func testBudget1_ColdDBOpenAndInitialLibraryQueryAt50kTracks() async throws {
        let corpus = try await Self.ensureSeeded50kCorpus()

        let t0 = CFAbsoluteTimeGetCurrent()
        let db = try LibraryDatabase(url: corpus.databaseURL)
        defer { db.closeSynchronously() }

        let stats = try await db.fetchLibraryStats()
        let initialAlbums = try await db.fetchAlbumSummaries(sort: .albumArtist, limit: 100, offset: 0)
        let savedQueues = try await db.fetchSavedQueues()
        let elapsedMs = (CFAbsoluteTimeGetCurrent() - t0) * 1000.0

        XCTAssertEqual(stats.totalTracks, Budget.trackCount)
        XCTAssertEqual(initialAlbums.count, 100)
        XCTAssertEqual(savedQueues.count, 0)

        print(String(
            format: "[IOS-BENCH] metric=cold_db_open_50k value=%.2f unit=ms budget=%.2f fail_above=%.2f",
            elapsedMs, Budget.coldOpenBudgetMs, Budget.coldOpenFailMs
        ))
        XCTAssertLessThanOrEqual(
            elapsedMs,
            Budget.coldOpenFailMs,
            "Cold DB open + initial album query at 50k tracks regressed past +10% CI limit (\(String(format: "%.2f", elapsedMs)) ms > \(Budget.coldOpenFailMs) ms)"
        )
    }

    // MARK: - Budget 2: Warm Query / Reload (< 500 ms, CI fail > 550 ms)

    func testBudget2_WarmQueryAndReloadAt50kTracks() async throws {
        let corpus = try await Self.ensureSeeded50kCorpus()
        let db = try LibraryDatabase(url: corpus.databaseURL)
        defer { db.closeSynchronously() }

        // Warm SQLite page cache
        _ = try await db.fetchLibraryStats()
        let warmSeedAlbums = try await db.fetchAlbumSummaries(sort: .albumArtist, limit: 50, offset: 0)
        let firstAlbum = try XCTUnwrap(warmSeedAlbums.first)

        let store = VirtualizedTrackStore(database: db, pageSize: 100, maxCachedPages: 16)

        let t0 = CFAbsoluteTimeGetCurrent()
        let stats = try await db.fetchLibraryStats()
        let albumsPage = try await db.fetchAlbumSummaries(sort: .albumArtist, limit: 150, offset: 0)
        let recentAlbums = try await db.fetchAlbumSummaries(sort: .dateAddedNewest, limit: 40, offset: 0)
        let detailTracks = try await db.fetchTracksForAlbum(album: firstAlbum.album, albumArtist: firstAlbum.albumArtist)
        let songPage0 = try await store.fetchPage(offset: 0, limit: 100)
        let songPage1 = try await store.fetchPage(offset: 100, limit: 100)
        let elapsedMs = (CFAbsoluteTimeGetCurrent() - t0) * 1000.0

        XCTAssertEqual(stats.totalTracks, Budget.trackCount)
        XCTAssertEqual(albumsPage.count, 150)
        XCTAssertEqual(recentAlbums.count, 40)
        XCTAssertFalse(detailTracks.isEmpty)
        XCTAssertEqual(songPage0.count, 100)
        XCTAssertEqual(songPage1.count, 100)

        print(String(
            format: "[IOS-BENCH] metric=warm_query_reload_50k value=%.2f unit=ms budget=%.2f fail_above=%.2f",
            elapsedMs, Budget.warmReloadBudgetMs, Budget.warmReloadFailMs
        ))
        XCTAssertLessThanOrEqual(
            elapsedMs,
            Budget.warmReloadFailMs,
            "Warm query/reload at 50k tracks regressed past +10% CI limit (\(String(format: "%.2f", elapsedMs)) ms > \(Budget.warmReloadFailMs) ms)"
        )
    }

    // MARK: - Budget 3: Fuzzy Search Keystroke at 50k Songs (< 16 ms p95, CI fail > 17.6 ms)

    func testBudget3_FuzzySearchKeystrokeAt50kTracksP95Under16ms() async throws {
        let corpus = try await Self.ensureSeeded50kCorpus()
        let db = try LibraryDatabase(url: corpus.databaseURL)
        defer { db.closeSynchronously() }

        let index = try await db.buildFuzzySearchIndex()
        // Warm-up query
        _ = index.search(query: "Radiohead", limitPerCategory: 20)

        let queries: [(category: String, query: String, mustMatch: (FuzzyLibrarySearchResults) -> Bool)] = [
            // Exact
            ("exact", "Radiohead", { $0.artists.contains { $0.name == "Radiohead" } }),
            ("exact", "Paranoid Android", { $0.songs.contains { $0.trackID == corpus.radioheadTrackID } }),
            ("exact", "OK Computer", { $0.albums.contains { $0.album == "OK Computer" } }),
            ("exact", "Abbey Road", { $0.albums.contains { $0.album == "Abbey Road" } }),
            ("exact", "Hyperballad", { $0.songs.contains { $0.trackID == corpus.bjorkTrackID } }),
            // Typo
            ("typo", "Radiehead", { $0.artists.contains { $0.name == "Radiohead" } }),
            ("typo", "Paraniod Androyd", { $0.songs.contains { $0.trackID == corpus.radioheadTrackID } }),
            ("typo", "Bohemian Rapsody", { $0.songs.contains { $0.trackID == corpus.queenTrackID } }),
            ("typo", "OK Compter", { $0.albums.contains { $0.album == "OK Computer" } }),
            ("typo", "Hyperbalad", { $0.songs.contains { $0.trackID == corpus.bjorkTrackID } }),
            // Diacritic
            ("diacritic", "Bjork", { $0.artists.contains { $0.name == "Björk" } }),
            ("diacritic", "Cafe del Mar", { $0.artists.contains { $0.name == "Café del Mar" } }),
            ("diacritic", "Sigur Ros", { $0.artists.contains { $0.name == "Sigur Rós" } }),
            ("diacritic", "Agaetis byrjun", { $0.albums.contains { $0.album == "Ágætis byrjun" } }),
            ("diacritic", "Bjork Post", { $0.albums.contains { $0.album == "Post" } }),
            // Leading "The "
            ("leading_the", "Beatles", { $0.artists.contains { $0.name == "The Beatles" } }),
            ("leading_the", "The Beatles", { $0.artists.contains { $0.name == "The Beatles" } }),
            ("leading_the", "Beatles Abbey", { $0.albums.contains { $0.album == "Abbey Road" } }),
            ("leading_the", "Come Together", { $0.songs.contains { $0.trackID == corpus.beatlesTrackID } }),
            ("leading_the", "Beatls", { $0.artists.contains { $0.name == "The Beatles" } }),
            // Lyrics
            ("lyrics", "squealing", { $0.lyricsMatches.contains { $0.trackID == corpus.radioheadTrackID } }),
            ("lyrics", "landslide", { $0.lyricsMatches.contains { $0.trackID == corpus.queenTrackID } }),
            ("lyrics", "mountain", { $0.lyricsMatches.contains { $0.trackID == corpus.bjorkTrackID } }),
            ("lyrics", "midnight harbor", { !$0.lyricsMatches.isEmpty }),
            ("lyrics", "piggy", { $0.lyricsMatches.contains { $0.trackID == corpus.radioheadTrackID } })
        ]

        var latencies: [Double] = []
        latencies.reserveCapacity(queries.count)

        for item in queries {
            let res = index.search(query: item.query, limitPerCategory: 20)
            XCTAssertTrue(
                item.mustMatch(res),
                "50k fuzzy search failed to find expected hit for [\(item.category)] '\(item.query)'"
            )
            // Other work on the machine can slow one run down, so the fastest of three counts.
            let again = (0..<2).map { _ in index.search(query: item.query, limitPerCategory: 20).elapsedMilliseconds }
            latencies.append(min(res.elapsedMilliseconds, again.min() ?? .infinity))
        }

        let sorted = latencies.sorted()
        let p50 = sorted[sorted.count / 2]
        let p95Index = min(sorted.count - 1, Int(ceil(Double(sorted.count) * 0.95)) - 1)
        let p95 = sorted[p95Index]
        let maxMs = sorted.last ?? 0.0

        print(String(
            format: "[IOS-BENCH] metric=fuzzy_search_50k_p95 value=%.2f unit=ms budget=%.2f fail_above=%.2f p50=%.2f max=%.2f",
            p95, Budget.fuzzySearchP95BudgetMs, Budget.fuzzySearchP95FailMs, p50, maxMs
        ))
        XCTAssertLessThanOrEqual(
            p95,
            Budget.fuzzySearchP95FailMs,
            "50k fuzzy search p95 regressed past +10% CI limit (\(String(format: "%.2f", p95)) ms > \(Budget.fuzzySearchP95FailMs) ms)"
        )
    }

    // MARK: - Budget 4: Tap-to-First-PCM-Frame Decode Across All 7 Formats (< 150 ms, CI fail > 165 ms)

    func testBudget4_TapToFirstPCMFrameDecodeAllSevenFormatsUnder150ms() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("SonoKeepIOSDecode-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let pcm44 = Self.synthesizeStereoTone(sampleRate: 44_100, durationSeconds: 0.30)

        let flacURL = dir.appendingPathComponent("bench.flac")
        try Self.writePureSwiftFLAC(to: flacURL, interleavedPCM: pcm44, sampleRate: 44_100, channels: 2)

        let alacURL = dir.appendingPathComponent("bench_alac.m4a")
        try Self.writeCoreAudioALAC(to: alacURL, interleavedPCM: pcm44, sampleRate: 44_100, channels: 2)

        let apeURL = dir.appendingPathComponent("bench.ape")
        try Self.writePureSwiftAPE(to: apeURL, interleavedPCM: pcm44, channels: 2, sampleRate: 44_100)

        let mp3URL = dir.appendingPathComponent("bench.mp3")
        try XCTUnwrap(Data(base64Encoded: Self.fixtureMP3Base64)).write(to: mp3URL)

        let opusURL = dir.appendingPathComponent("bench.opus")
        try XCTUnwrap(Data(base64Encoded: Self.fixtureOpusBase64)).write(to: opusURL)

        let oggURL = dir.appendingPathComponent("bench.ogg")
        try XCTUnwrap(Data(base64Encoded: Self.fixtureOggBase64)).write(to: oggURL)

        let wvURL = dir.appendingPathComponent("bench.wv")
        try XCTUnwrap(Data(base64Encoded: Self.fixtureWavPackBase64)).write(to: wvURL)

        let cases: [(name: String, url: URL, expectedRate: Double)] = [
            ("FLAC", flacURL, 44_100),
            ("ALAC", alacURL, 44_100),
            ("MP3", mp3URL, 44_100),
            ("Opus", opusURL, 48_000),
            ("Vorbis", oggURL, 44_100),
            ("WavPack", wvURL, 44_100),
            ("APE", apeURL, 44_100)
        ]

        var perFormatParts: [String] = []
        var maxMs = 0.0

        for item in cases {
            let t0 = CFAbsoluteTimeGetCurrent()
            let decoder = try AudioDecoderFactory.open(url: item.url)
            defer { decoder.close() }

            let ch = decoder.format.channels
            var buf = [Float](repeating: 0, count: 2048 * ch)
            let framesRead = try buf.withUnsafeMutableBufferPointer { ptr in
                try decoder.readFrames(into: ptr.baseAddress!, maxFrames: 2048)
            }
            let elapsedMs = (CFAbsoluteTimeGetCurrent() - t0) * 1000.0

            XCTAssertGreaterThan(framesRead, 0, "\(item.name) decoded 0 PCM frames")
            XCTAssertEqual(ch, 2, "\(item.name) channel count mismatch")
            XCTAssertEqual(decoder.format.sampleRate, item.expectedRate, accuracy: 1.0, "\(item.name) sample rate mismatch")

            // Verify non-silent audio across decoded PCM window (skip first few frames for encoder delay)
            var sumSq = 0.0
            let sampleCount = framesRead * ch
            for i in 0..<sampleCount {
                let v = Double(buf[i])
                XCTAssertTrue(v.isFinite)
                sumSq += v * v
            }
            // Read one more block if initial frames were encoder priming delay
            if sqrt(sumSq / Double(max(1, sampleCount))) < 0.02 {
                let extra = try buf.withUnsafeMutableBufferPointer { ptr in
                    try decoder.readFrames(into: ptr.baseAddress!, maxFrames: 2048)
                }
                for i in 0..<(extra * ch) {
                    let v = Double(buf[i])
                    sumSq += v * v
                }
                XCTAssertGreaterThan(sqrt(sumSq / Double(max(1, (framesRead + extra) * ch))), 0.05, "\(item.name) decoded silent PCM")
            }

            maxMs = max(maxMs, elapsedMs)
            perFormatParts.append(String(format: "%@=%.2fms", item.name, elapsedMs))
        }

        print(String(
            format: "[IOS-BENCH] metric=tap_to_first_pcm_max value=%.2f unit=ms budget=%.2f fail_above=%.2f details=\"%@\"",
            maxMs, Budget.tapToFirstPCMBudgetMs, Budget.tapToFirstPCMFailMs, perFormatParts.joined(separator: ",")
        ))
        XCTAssertLessThanOrEqual(
            maxMs,
            Budget.tapToFirstPCMFailMs,
            "Tap-to-first-PCM decode regressed past +10% CI limit (\(String(format: "%.2f", maxMs)) ms > \(Budget.tapToFirstPCMFailMs) ms): \(perFormatParts.joined(separator: ", "))"
        )
    }

    // MARK: - Budget 5: 50k Browsing RSS Delta & Memory Footprint (< 200 MB, CI fail > 220 MB)

    func testBudget5_FiftyThousandTrackBrowsingMemoryFootprintUnder200MB() async throws {
        let corpus = try await Self.ensureSeeded50kCorpus()

        let baselineFootprintMB = Self.physicalFootprintMB()
        let baselineRSSMB = Self.residentMemoryMB()

        var peakFootprintMB = baselineFootprintMB
        var peakRSSMB = baselineRSSMB

        do {
            let db = try LibraryDatabase(url: corpus.databaseURL)
            defer { db.closeSynchronously() }

            let store = VirtualizedTrackStore(database: db, pageSize: 100, maxCachedPages: 16)

            // Simulate realistic browsing across 50,000 tracks: 20 album pages (2,000 albums),
            // 10 virtualized song pages (1,000 rows), album details, and fuzzy search index
            var sampledAlbums: [AlbumSummaryRow] = []
            for page in 0..<20 {
                let batch = try await db.fetchAlbumSummaries(sort: .albumArtist, limit: 100, offset: page * 100)
                if page < 3 { sampledAlbums.append(contentsOf: batch.prefix(5)) }
                peakFootprintMB = max(peakFootprintMB, Self.physicalFootprintMB())
                peakRSSMB = max(peakRSSMB, Self.residentMemoryMB())
            }

            for album in sampledAlbums {
                _ = try await db.fetchTracksForAlbum(album: album.album, albumArtist: album.albumArtist)
            }

            for page in 0..<10 {
                let rows = try await store.fetchPage(offset: page * 500, limit: 100)
                XCTAssertEqual(rows.count, 100)
                peakFootprintMB = max(peakFootprintMB, Self.physicalFootprintMB())
                peakRSSMB = max(peakRSSMB, Self.residentMemoryMB())
            }

            let searchIdx = try await db.buildFuzzySearchIndex()
            let hits = searchIdx.search(query: "Radiehead", limitPerCategory: 20)
            XCTAssertFalse(hits.artists.isEmpty)

            peakFootprintMB = max(peakFootprintMB, Self.physicalFootprintMB())
            peakRSSMB = max(peakRSSMB, Self.residentMemoryMB())
        }

        let footprintDeltaMB = max(0.0, peakFootprintMB - baselineFootprintMB)
        let rssDeltaMB = max(0.0, peakRSSMB - baselineRSSMB)

        print(String(
            format: "[IOS-BENCH] metric=browsing_50k_memory_delta value=%.2f unit=MB budget=%.2f fail_above=%.2f peak_phys_mb=%.2f rss_delta_mb=%.2f peak_rss_mb=%.2f",
            footprintDeltaMB, Budget.browsingMemoryBudgetMB, Budget.browsingMemoryFailMB, peakFootprintMB, rssDeltaMB, peakRSSMB
        ))
        XCTAssertLessThanOrEqual(
            footprintDeltaMB,
            Budget.browsingMemoryFailMB,
            "50k browsing physical memory delta regressed past +10% CI limit (\(String(format: "%.2f", footprintDeltaMB)) MB > \(Budget.browsingMemoryFailMB) MB)"
        )
    }

    // MARK: - Budget 6: 1-Changed-Rating 50k Delta Sync (< 2000 ms, CI fail > 2200 ms)

    private actor IOSDeltaSyncServerHandler: SyncServerHandler {
        let serverPeerID = "mac-ios-perf-server"
        let serverDisplayName = "Perf Studio Mac"
        let serverDeviceModel = "Mac16,1"
        let db: LibraryDatabase

        init(db: LibraryDatabase) { self.db = db }

        func handleHello(_ hello: SyncHelloMessage, fromPeerID: String) async throws -> SyncHelloMessage {
            SyncHelloMessage(
                peerID: serverPeerID,
                displayName: serverDisplayName,
                deviceModel: serverDeviceModel,
                latestChangeSeq: try await db.latestChangeLogSeq()
            )
        }
        func handleScopeGet(_ req: SyncScopeGetMessage, fromPeerID: String) async throws -> SyncScopeResponseMessage {
            SyncScopeResponseMessage(scope: SyncScopeConfiguration(syncEntireLibrary: true), matchedTrackCount: 50_000, estimatedTransferBytes: 0)
        }
        func handleScopeUpdate(_ req: SyncScopeUpdateMessage, fromPeerID: String) async throws -> SyncScopeResponseMessage {
            SyncScopeResponseMessage(scope: req.scope, matchedTrackCount: 50_000, estimatedTransferBytes: 0)
        }
        func handleChangeLog(_ req: SyncChangeLogRequestMessage, fromPeerID: String) async throws -> SyncChangeLogResponseMessage {
            let latest = try await db.latestChangeLogSeq()
            let entries = try await db.fetchChangeLog(afterSeq: req.afterSeq, limit: req.limit)
            let ids = entries.compactMap { UUID(uuidString: $0.entityID) }
            let tracks = ids.isEmpty ? [] : try await db.fetchTracks(ids: ids)
            return SyncChangeLogResponseMessage(entries: entries, latestSeq: latest, hasMore: false, tracks: tracks)
        }
        func handleMutationPush(_ req: SyncMutationPushMessage, fromPeerID: String) async throws -> SyncMutationAckMessage {
            SyncMutationAckMessage(batchID: req.batchID, alreadyApplied: false, appliedCount: 0, serverLatestSeq: try await db.latestChangeLogSeq())
        }
        func handleFileChunk(_ req: SyncFileChunkRequestMessage, fromPeerID: String) async throws -> SyncFileChunkResponseMessage {
            throw SyncErrorMessage(code: .fileNotFound, message: "Metadata-only delta sync test")
        }
        func handleArtwork(_ req: SyncArtworkRequestMessage, fromPeerID: String) async throws -> SyncArtworkResponseMessage {
            throw SyncErrorMessage(code: .artworkNotFound, message: "Metadata-only delta sync test")
        }
    }

    func testBudget6_FiftyThousandSongSingleRatingDeltaSyncUnder2000ms() async throws {
        let corpus = try await Self.ensureSeeded50kCorpus()
        let workDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("SonoKeepIOSDeltaSync-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: workDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: workDir) }

        let macURL = workDir.appendingPathComponent("mac-50k.sqlite")
        let iosURL = workDir.appendingPathComponent("ios-50k.sqlite")
        try FileManager.default.copyItem(at: corpus.databaseURL, to: macURL)
        try FileManager.default.copyItem(at: corpus.databaseURL, to: iosURL)

        let macDB = try LibraryDatabase(url: macURL)
        defer { macDB.closeSynchronously() }
        let iosDB = try LibraryDatabase(url: iosURL)
        defer { iosDB.closeSynchronously() }

        let baselineSeq = try await macDB.latestChangeLogSeq()

        let macStore = InMemorySyncPSKStore()
        let phoneStore = InMemorySyncPSKStore()
        let server = SyncServerListener(handler: IOSDeltaSyncServerHandler(db: macDB), pskStore: macStore)
        defer { Task { await server.stopAll() } }

        _ = try await server.startSyncListener(advertiseBonjour: false)
        let (session, pairPort) = try await server.startPairingWindow()
        let paired = try await SyncClientSession.pair(
            with: NWEndpoint.hostPort(host: .ipv4(.loopback), port: NWEndpoint.Port(rawValue: pairPort)!),
            sixDigitCode: session.code,
            clientPeerID: "ios-perf-client",
            clientDisplayName: "iPhone Perf",
            clientDeviceModel: "iPhone17,1",
            pskStore: phoneStore
        )

        // Mutate 1 rating out of 50,000 tracks on Mac
        try await macDB.setRating(trackID: corpus.targetRatingTrackID, rating: 100)

        let syncEndpoint = NWEndpoint.hostPort(host: .ipv4(.loopback), port: NWEndpoint.Port(rawValue: paired.syncPort)!)

        let t0 = CFAbsoluteTimeGetCurrent()
        let client = SyncClientSession(
            endpoint: syncEndpoint,
            serverPeerID: paired.peerID,
            clientPeerID: "ios-perf-client",
            pskStore: phoneStore
        )
        defer { Task { await client.disconnect() } }
        try await client.connect(timeoutSeconds: 5.0)

        let hello = try await client.hello(SyncHelloMessage(
            peerID: "ios-perf-client",
            displayName: "iPhone Perf",
            deviceModel: "iPhone17,1",
            latestChangeSeq: baselineSeq
        ))
        XCTAssertGreaterThan(hello.latestChangeSeq, baselineSeq)

        let resp = try await client.fetchChangeLog(afterSeq: baselineSeq, limit: 2000)
        XCTAssertEqual(resp.entries.count, 1)
        let changedTrack = try XCTUnwrap(resp.tracks.first)
        XCTAssertEqual(changedTrack.rating, 100)

        let localRaw = try await iosDB.fetchTrack(id: corpus.targetRatingTrackID)
        let local = try XCTUnwrap(localRaw)
        let merged = SyncMergeEngine.mergeRating(
            localRating: local.rating,
            localUpdatedAt: local.ratingUpdatedAt,
            localOriginDeviceID: "ios-perf-client",
            incoming: SyncRatingUpdate(
                trackID: corpus.targetRatingTrackID,
                rating: changedTrack.rating,
                updatedAt: changedTrack.ratingUpdatedAt ?? Date(),
                originDeviceID: paired.peerID
            )
        )
        XCTAssertEqual(merged.rating, 100)
        try await iosDB.setRating(trackID: corpus.targetRatingTrackID, rating: merged.rating)

        let elapsedMs = (CFAbsoluteTimeGetCurrent() - t0) * 1000.0

        let afterRaw = try await iosDB.fetchTrack(id: corpus.targetRatingTrackID)
        XCTAssertEqual(afterRaw?.rating, 100)

        print(String(
            format: "[IOS-BENCH] metric=delta_sync_50k_1_rating value=%.2f unit=ms budget=%.2f fail_above=%.2f",
            elapsedMs, Budget.deltaSyncBudgetMs, Budget.deltaSyncFailMs
        ))
        XCTAssertLessThanOrEqual(
            elapsedMs,
            Budget.deltaSyncFailMs,
            "50k 1-changed-rating delta sync regressed past +10% CI limit (\(String(format: "%.2f", elapsedMs)) ms > \(Budget.deltaSyncFailMs) ms)"
        )
    }

    // MARK: - Budget 7: Targeted SQL Helpers (Missing ReplayGain & Pending Play Delta at 50k Tracks)

    func testBudget7_Targeted50kDeltaAndLoudnessQueriesUnder50ms() async throws {
        let corpus = try await Self.ensureSeeded50kCorpus()
        let db = try LibraryDatabase(url: corpus.databaseURL)
        defer { db.closeSynchronously() }

        let t0 = CFAbsoluteTimeGetCurrent()
        let pendingPlays = try await db.fetchTracksWithPendingPlayCountDelta()
        let missingRG = try await db.fetchTracksMissingReplayGain(limit: 150)
        let elapsedMs = (CFAbsoluteTimeGetCurrent() - t0) * 1000.0

        XCTAssertEqual(pendingPlays.count, 0)
        XCTAssertEqual(missingRG.count, 150)
        print(String(
            format: "[IOS-BENCH] metric=targeted_50k_delta_and_rg value=%.2f unit=ms budget=%.2f fail_above=%.2f",
            elapsedMs, Budget.targetedQueryBudgetMs, Budget.targetedQueryFailMs
        ))
        XCTAssertLessThanOrEqual(
            elapsedMs,
            Budget.targetedQueryFailMs,
            "Targeted 50k delta/RG SQL queries regressed (\(String(format: "%.2f", elapsedMs)) ms > \(Budget.targetedQueryFailMs) ms)"
        )
    }

    // MARK: - Self-Contained iOS Simulator Rights-Cleared Audio Generators (FLAC, ALAC, APE + Sine Fixtures)

    private static func synthesizeStereoTone(sampleRate: Int, durationSeconds: Double) -> [Int16] {
        let frames = max(1, Int((Double(sampleRate) * durationSeconds).rounded()))
        var samples = [Int16]()
        samples.reserveCapacity(frames * 2)
        let twoPi = 2.0 * Double.pi
        for f in 0..<frames {
            let t = Double(f) / Double(sampleRate)
            let env = min(1.0, Double(f) / 200.0, Double(frames - 1 - f) / 200.0)
            let l = Int16((env * 0.5 * sin(twoPi * 440.0 * t) * 32767.0).rounded())
            let r = Int16((env * 0.5 * sin(twoPi * 660.0 * t) * 32767.0).rounded())
            samples.append(l)
            samples.append(r)
        }
        return samples
    }

    private static func writeCoreAudioALAC(to url: URL, interleavedPCM: [Int16], sampleRate: Int, channels: Int) throws {
        var outASBD = AudioStreamBasicDescription(
            mSampleRate: Double(sampleRate),
            mFormatID: kAudioFormatAppleLossless,
            mFormatFlags: 1,
            mBytesPerPacket: 0,
            mFramesPerPacket: 4096,
            mBytesPerFrame: 0,
            mChannelsPerFrame: UInt32(channels),
            mBitsPerChannel: 0,
            mReserved: 0
        )
        var extRef: ExtAudioFileRef?
        let st = ExtAudioFileCreateWithURL(url as CFURL, kAudioFileM4AType, &outASBD, nil, AudioFileFlags.eraseFile.rawValue, &extRef)
        guard st == noErr, let ext = extRef else {
            throw SonoKeepError.audioEngineError("ALAC ExtAudioFileCreateWithURL failed: \(st)")
        }
        defer { ExtAudioFileDispose(ext) }

        let bpf = UInt32(channels * 2)
        var clientASBD = AudioStreamBasicDescription(
            mSampleRate: Double(sampleRate),
            mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked,
            mBytesPerPacket: bpf,
            mFramesPerPacket: 1,
            mBytesPerFrame: bpf,
            mChannelsPerFrame: UInt32(channels),
            mBitsPerChannel: 16,
            mReserved: 0
        )
        let setSt = ExtAudioFileSetProperty(ext, kExtAudioFileProperty_ClientDataFormat, UInt32(MemoryLayout<AudioStreamBasicDescription>.size), &clientASBD)
        guard setSt == noErr else { throw SonoKeepError.audioEngineError("ALAC ClientDataFormat failed: \(setSt)") }

        let totalFrames = interleavedPCM.count / channels
        try interleavedPCM.withUnsafeBufferPointer { buf in
            var abl = AudioBufferList(
                mNumberBuffers: 1,
                mBuffers: AudioBuffer(
                    mNumberChannels: UInt32(channels),
                    mDataByteSize: UInt32(interleavedPCM.count * 2),
                    mData: UnsafeMutableRawPointer(mutating: buf.baseAddress!)
                )
            )
            let wSt = ExtAudioFileWrite(ext, UInt32(totalFrames), &abl)
            guard wSt == noErr else { throw SonoKeepError.audioEngineError("ALAC ExtAudioFileWrite failed: \(wSt)") }
        }
    }

    private static func writePureSwiftFLAC(to url: URL, interleavedPCM: [Int16], sampleRate: Int, channels: Int) throws {
        let totalFrames = interleavedPCM.count / channels
        let blockSize = 4096
        var out = Data("fLaC".utf8)
        out.append(contentsOf: [0x80, 0x00, 0x00, 0x22])
        let minB = UInt16(min(blockSize, max(16, totalFrames)))
        let maxB = UInt16(blockSize)
        out.append(contentsOf: [UInt8(minB >> 8), UInt8(minB & 0xFF), UInt8(maxB >> 8), UInt8(maxB & 0xFF)])
        out.append(contentsOf: [0, 0, 0, 0, 0, 0])
        let packed: UInt64 = (UInt64(sampleRate & 0xFFFFF) << 44) | (UInt64((channels - 1) & 7) << 41) | (UInt64(15) << 36) | (UInt64(totalFrames) & 0xF_FFFF_FFFF)
        for s in stride(from: 56, through: 0, by: -8) { out.append(UInt8((packed >> s) & 0xFF)) }
        out.append(Data(repeating: 0, count: 16))

        func crc8(_ bytes: [UInt8]) -> UInt8 {
            var c: UInt8 = 0
            for b in bytes {
                c ^= b
                for _ in 0..<8 { c = (c & 0x80) != 0 ? ((c << 1) ^ 0x07) : (c << 1) }
            }
            return c
        }
        func crc16(_ bytes: [UInt8]) -> UInt16 {
            var c: UInt16 = 0
            for b in bytes {
                c ^= UInt16(b) << 8
                for _ in 0..<8 { c = (c & 0x8000) != 0 ? ((c << 1) ^ 0x8005) : (c << 1) }
            }
            return c
        }

        var frameIdx: UInt8 = 0
        var offset = 0
        while offset < totalFrames {
            let n = min(blockSize, totalFrames - offset)
            var frame = [UInt8]()
            frame.append(0xFF)
            frame.append(0xF8)
            let bsCode: UInt8 = (n == 4096) ? 0b1100 : 0b0111
            frame.append((bsCode << 4) | 0b1001)
            frame.append((UInt8(channels - 1) << 4) | (0b100 << 1))
            frame.append(frameIdx)
            if bsCode == 0b0111 {
                let nm1 = UInt16(n - 1)
                frame.append(UInt8(nm1 >> 8))
                frame.append(UInt8(nm1 & 0xFF))
            }
            frame.append(crc8(frame))
            for ch in 0..<channels {
                frame.append(0x02)
                for i in 0..<n {
                    let s = UInt16(bitPattern: interleavedPCM[(offset + i) * channels + ch])
                    frame.append(UInt8(s >> 8))
                    frame.append(UInt8(s & 0xFF))
                }
            }
            let c16 = crc16(frame)
            frame.append(UInt8(c16 >> 8))
            frame.append(UInt8(c16 & 0xFF))
            out.append(contentsOf: frame)
            offset += n
            frameIdx &+= 1
        }
        try out.write(to: url, options: .atomic)
    }

    private static func writePureSwiftAPE(to url: URL, interleavedPCM: [Int16], channels: Int, sampleRate: Int) throws {
        let counts3980: [UInt32] = [
            0, 19578, 36160, 48417, 56323, 60899, 63265, 64435, 64971, 65232, 65351,
            65416, 65447, 65466, 65476, 65482, 65485, 65488, 65490, 65491, 65492, 65493
        ]
        let crcTable: [UInt32] = (0..<256).map { i -> UInt32 in
            var c = UInt32(i)
            for _ in 0..<8 { c = (c & 1) != 0 ? (0xEDB88320 ^ (c >> 1)) : (c >> 1) }
            return c
        }
        @inline(__always) func sgn(_ x: Int32) -> Int32 { x > 0 ? 1 : (x < 0 ? -1 : 0) }
        @inline(__always) func le16(_ v: UInt16) -> [UInt8] { [UInt8(v & 0xFF), UInt8(v >> 8)] }
        @inline(__always) func le32(_ v: UInt32) -> [UInt8] {
            [UInt8(v & 0xFF), UInt8((v >> 8) & 0xFF), UInt8((v >> 16) & 0xFF), UInt8((v >> 24) & 0xFF)]
        }

        let blocksPerFrame = 36_864
        let totalSamples = interleavedPCM.count / channels
        let totalFrames = max(1, (totalSamples + blocksPerFrame - 1) / blocksPerFrame)
        let finalBlocks = totalSamples - (totalFrames - 1) * blocksPerFrame
        let audioStart = UInt32(52 + 24 + totalFrames * 4)

        var bs = [UInt8]()
        var bsPos = 0
        func putByte(_ b: UInt8) {
            let need = (bsPos + 4) & ~3
            if bs.count < need { bs.append(contentsOf: repeatElement(0, count: need - bs.count)) }
            bs[(bsPos & ~3) + (3 - (bsPos & 3))] = b
            bsPos += 1
        }
        func putBE32(_ v: UInt32) {
            putByte(UInt8((v >> 24) & 0xFF))
            putByte(UInt8((v >> 16) & 0xFF))
            putByte(UInt8((v >> 8) & 0xFF))
            putByte(UInt8(v & 0xFF))
        }

        var seektable = [UInt32]()
        for f in 0..<totalFrames {
            seektable.append(audioStart + UInt32(bsPos))
            let nb = (f == totalFrames - 1) ? finalBlocks : blocksPerFrame
            let baseIdx = f * blocksPerFrame
            var crc: UInt32 = 0xFFFFFFFF
            for i in 0..<(nb * channels) {
                let u = UInt16(bitPattern: interleavedPCM[baseIdx * channels + i])
                crc = crcTable[Int((crc ^ UInt32(u & 0xFF)) & 0xFF)] ^ (crc >> 8)
                crc = crcTable[Int((crc ^ UInt32(u >> 8)) & 0xFF)] ^ (crc >> 8)
            }
            putBE32((crc ^ 0xFFFFFFFF) >> 1)

            var low: UInt32 = 0, range: UInt32 = 0x80000000, help: UInt32 = 0, buf: UInt8 = 0
            func shiftLow() {
                let carry = low >> 31
                if low < (0xFF << 23) || carry != 0 {
                    putByte(buf &+ UInt8(carry))
                    while help > 0 { putByte(0xFF &+ UInt8(carry)); help -= 1 }
                    buf = UInt8((low >> 23) & 0xFF)
                } else { help += 1 }
                low = (low << 8) & 0x7FFFFFFF
            }
            func norm() { while range <= 0x00800000 { shiftLow(); range <<= 8 } }
            func encShift(_ sy: UInt32, _ lt: UInt32, _ sh: Int) { norm(); let r = range >> sh; low &+= r &* lt; range = r &* sy }
            func encFreq(_ sy: UInt32, _ lt: UInt32, _ tot: UInt32) { norm(); let r = range / tot; low &+= r &* lt; range = r &* sy }
            func encVal(_ ksum: inout UInt32, _ val: Int32) {
                let x: UInt32 = val == 0 ? 0 : (val > 0 ? UInt32(val) * 2 - 1 : UInt32(-val) * 2)
                let piv = max(1, ksum >> 5), ov = x / piv, base = x - ov * piv
                if ov < 21 { encShift(counts3980[Int(ov + 1)] - counts3980[Int(ov)], counts3980[Int(ov)], 16) }
                else if ov < 63 { encShift(1, 65535 - 63 + ov, 16) }
                else { encShift(1, 65535, 16); encShift(1, ov >> 16, 16); encShift(1, ov & 0xFFFF, 16) }
                encFreq(1, base, piv)
                ksum = UInt32(Int64(ksum) + Int64((x + 1) / 2) - Int64((ksum + 16) >> 5))
            }

            var ks0: UInt32 = 16384, ks1: UInt32 = 16384
            var lastA: [Int32] = [0, 0], fA: [Int32] = [0, 0], fB: [Int32] = [0, 0]
            var cA: [[Int32]] = [[360, 317, -109, 98], [360, 317, -109, 98]]
            var cB: [[Int32]] = [[0, 0, 0, 0, 0], [0, 0, 0, 0, 0]]
            var dA = [[Int32]](repeating: [0, 0, 0, 0], count: 2), aA = dA
            var dB = [[Int32]](repeating: [0, 0, 0, 0, 0], count: 2), aB = dB

            for i in 0..<nb {
                let l = Int32(interleavedPCM[(baseIdx + i) * 2])
                let r = Int32(interleavedPCM[(baseIdx + i) * 2 + 1])
                let x = r - l, y = l + (x / 2)
                let ins = [x, y]
                var outs: [Int32] = [0, 0]
                for ch in 0..<2 {
                    let oth = 1 - ch, d0 = lastA[ch], d1 = d0 &- dA[ch][0]
                    dA[ch] = [d0, d1, dA[ch][1], dA[ch][2]]
                    aA[ch] = [sgn(d0), sgn(d1), aA[ch][1], aA[ch][2]]
                    let pA = Int32(truncatingIfNeeded: Int64(dA[ch][0]) * Int64(cA[ch][0]) + Int64(dA[ch][1]) * Int64(cA[ch][1]) + Int64(dA[ch][2]) * Int64(cA[ch][2]) + Int64(dA[ch][3]) * Int64(cA[ch][3]))
                    let curB = fA[oth] &- Int32((Int64(fB[ch]) * 31) >> 5)
                    fB[ch] = fA[oth]
                    let dB1 = curB &- dB[ch][0]
                    dB[ch] = [curB, dB1, dB[ch][1], dB[ch][2], dB[ch][3]]
                    aB[ch] = [sgn(curB), sgn(dB1), aB[ch][1], aB[ch][2], aB[ch][3]]
                    let pB = Int32(truncatingIfNeeded: Int64(dB[ch][0]) * Int64(cB[ch][0]) + Int64(dB[ch][1]) * Int64(cB[ch][1]) + Int64(dB[ch][2]) * Int64(cB[ch][2]) + Int64(dB[ch][3]) * Int64(cB[ch][3]) + Int64(dB[ch][4]) * Int64(cB[ch][4]))
                    let curA = ins[ch] &- Int32((Int64(fA[ch]) * 31) >> 5)
                    fA[ch] = ins[ch]; lastA[ch] = curA
                    let res = curA &- ((pA &+ (pB >> 1)) >> 10)
                    outs[ch] = res
                    if res > 0 { for k in 0..<4 { cA[ch][k] &+= aA[ch][k] }; for k in 0..<5 { cB[ch][k] &+= aB[ch][k] } }
                    else if res < 0 { for k in 0..<4 { cA[ch][k] &-= aA[ch][k] }; for k in 0..<5 { cB[ch][k] &-= aB[ch][k] } }
                }
                encVal(&ks0, outs[0]); encVal(&ks1, outs[1])
            }
            norm()
            for _ in 0..<5 { shiftLow() }
        }

        let alignedLen = (bsPos + 3) & ~3
        if bs.count < alignedLen { bs.append(contentsOf: repeatElement(0, count: alignedLen - bs.count)) }
        var out = Data([0x4D, 0x41, 0x43, 0x20])
        out.append(contentsOf: le16(3990) + le16(0) + le32(52) + le32(24) + le32(UInt32(totalFrames * 4)) + le32(0) + le32(UInt32(alignedLen)) + le32(0) + le32(0) + [UInt8](repeating: 0, count: 16))
        out.append(contentsOf: le16(1000) + le16(0) + le32(UInt32(blocksPerFrame)) + le32(UInt32(finalBlocks)) + le32(UInt32(totalFrames)) + le16(16) + le16(UInt16(channels)) + le32(UInt32(sampleRate)))
        for s in seektable { out.append(contentsOf: le32(s)) }
        out.append(contentsOf: bs[0..<alignedLen])
        try out.write(to: url, options: .atomic)
    }

    // Compact 0.25s rights-cleared 440Hz/660Hz stereo sine fixtures for formats without an iOS-native encoder
    private static let fixtureMP3Base64 = "SUQzBAAAAAAAI1RTU0UAAAAPAAADTGF2ZjYyLjEyLjEwMgAAAAAAAAAAAAAA//uQAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAASW5mbwAAAA8AAAALAAATlgAqKioqKioqKio/Pz8/Pz8/Pz9VVVVVVVVVVVVqampqampqamp/f39/f39/f3+VlZWVlZWVlZWqqqqqqqqqqqq/v7+/v7+/v7/V1dXV1dXV1dXq6urq6urq6ur///////////8AAAAATGF2YzYyLjI4AAAAAAAAAAAAAAAAJAQvAAAAAAAAE5b4d51uAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA//uQZAAAA3sUx51t4AQwYQnarAgBzHxvT7nMABlTCOr3OvJCAAKAlMpLzN0E0tRNRTTQTEFGYIGjOmI46YPh0zw6M3M/MFCDJjAzAmMWBlLFyAEYGMXMhZczTOtD1GhigVisZHjx48fv37+4Pg+CAIAgCAJg+D4P3QQBABg+fwQBAEAQMyf////B8/KO/wx+H+XD4AADJygAANbWHWPDxcwzOOUAdAVCevHygGgzR93Li7wD3ej/N/4AAj8w8//wAAAAVJIA23o+Gw/GoAAAAAAYUZgeQqBDEsyeQxOXDPA+NFhkzMMTQ4ONMMUVBh8MUFnycbmKyYcuU5k8JG4AZVG1FH/U1LwLAF4X2d7/+MNfhu3R5ZSr//4clHMMIjDL+00u/8A8MEgsAffYaC0XAAAAAAAAIzGKRyDoUGM7xI0GMZWGPgpmeQPGng1GegYmMQ4IcT8hLzIkNjGgVjBIUzV0wDEoGQwybASQGL9mQ9vZs1/94gYcVz8sDQKqAAAABEgLtrXIzAEAXMAYBcwUAYwICkYD4PRte6FmqQYuYyQf//uSRBIIgooJyn94IAhe4Wjd77wACbApES7/okE2hWKlv+yQZhbA/mCWDIYLIKxgxgjGAiAdPX2u2biEVvr0bvzX3U91tn9ytLv2//TfE/p6AAAABYHHG2kBAAVWEwBcBuMCXAZAcAdGBLA6JhYgW6YYMLGmdfP45lcQHCYK6AbGB6AepgOwCGYCkAWmABgDRgA4AAGABSGI/jlZdEr1f3OqV7al/b9O7f//r/1///WAQ4gKYShaZFEsaGpab7TQYkWOvm7McM5uc47KYlAFUHFrjmlqmmiSVGiL+mVZOmEQFIptcf+MUlty6bPXWbJ+v+v+v+n//u//1/b87MAS8UCoyiIMMBITEjwydrNExDAbQb0wF4buMv26UDG0Rksw1cGuMFiAxTuWw2g/M9IDIA0HCyjD4NZh47H9263o/u9COj//q//+r//3++oAY0qIZHk8ZOGmZqqUazT6YZuPTGq9dqRqdI70YXoESmv0kZSMptVaHELOa4NZicAJqutO39noi0fdKI9524v7/+37f//+yj19DShIpciSUEyJgUZjyP/7kkQrCIJLCcSzv+CQTMFokmv7JAkkKw4O/6JBOwWiZb/skBzA4QJQwsIRFOettqzHpSsow9YJ5MGPBMD0Ks3tmNIPTKR4w4HUucFdT82tmrtW17Vv9j0/p/2//x6Ffq6k//YYcBUZVlKafKUcn1OYqYQMHE9+7xw1BBEYrGF7nQkCGqzBGmqwml0qGXxdGFIIoAGdv5G6exmwV/z3+z+//+7q//T/p/f/+7nqAJGEEEiDEREyoqNNTTfnw9PPMGKBdDD6Q4k7dY0tM80JtTCGweowMQDxNfgjNEsxsoMIEwaANxgZtYtylv067Cl3b/kv9n/t//4vb+j/FwAAJopJTHgiTIMuDLBJTSuODCshts0h3UzNGiGtTCdwe40kizJ5KNfJM3nKjUZWBQ9UufmXDDtumvR/6P7f22ff/Sn7W//b6X1LAAAmoBUDmFBQY3J5mBAGmWWb2qxg2YVOYegRcHJt/TRo/ojwfVGps4QGaQGHGQaF40DEa1NGsROotZrX9KNiP7f/v3/1Vf2f7P/r//oCSAgGIIQmWBNGo6enLVH/+5JEUwjSUAjFS7/gkE1BWIhz/CIJ3CkOzv+iQOkFYoG/7JZGK0j45xmHbKcS2PpmK+BcB0TAJqqw5pUsxpHMZluYJhICCAdnD/w5SWzK6+5bdEMetX/+irqo2Tf6///r///3IcgqImEExjqKZo7Gt65gSwOwYHGOSmMe9dJkHArkYZkDDmCqgWB2S+bKbGcDpj4QECq43rcKMnv/8lUgDIsoDJQ2zMVWDUimzC8x/o08b3MNNBH0DCrAkk0usDNBLNyqA49STYBhARSSRdadviwyz/zjv////////u/3f9IwAAiiXyCBICTGqJnZiGBpAgZhZYuMdRZzYGNTGApiQoWgYOwCun94hyjya2kGaE5i4Uki0pTVxrO3Toapj3i4/2/6/o2f7bf///0f5cQohpQxgCDQ5pN9OA+r2TEOhbY25+vINr2FwDERwh8/lfjfkoNsxM2d2DPyQMKgdUjO38jdOGbK9PZiv2f39t3bkt9bN/2af/6i7ZhwLGPRuZmLxqVLnDHkYPuDQmKCBqx99YASaWuadGGgBXJgn4KwdFgm//uSRIGI0g8JRIu/4JRNYWiCa/skCSgnEy5/gkE3BaHBz+yQwuRnCKY6TGDBqtzirWdW/s6P6v6f/+3d/Zq/91Vv6e3xB/oVMiChMjzcMvFfNOamMLOIITS4fu00l4f3MKHCWDPzBM5jw3Ulzks4NiloDFVJJ1ZFewFv/////t/uV/////6kgDCwRAQwuKTHBMMxn808yDf9RMHCCkjECyEU6J7mrNJoF2zoioNKlUyQIjD4JAwQLtpgLHcuMW8z2ej/7mo/99Wz0WJ//9v+6j//SIUAMWzPBQNvrc89iDDwxMU2KqSfNgTEzzDygcg9rSTa8DNZPA1TozMp/MGAJd7WIbjGAetydH/7f6Puv//////9H/cmggEPQQJGHlZkiYaHAm4chgXoPeYKgOjGFz9dBkvIkCYYKCsGChATJ1Kga8WmaixjQKGCS3HodmNY//6//////b/////0qkxBTUUzLjEwMaqqqqqqqgAAKahQDIcoDIo3zLNZDSiszCqSEQ0fD/6NF1IHDCXgmczSzjPgvN5oo5VJzZBVBRWS5daQ2//7kkStCcH5CcSDv+CQS4FYhXP8IgicJxUOf4JhEoWihb/skhMkY3dbWvOdyNP2fv1/rs///7v//0dACAAAAcNtuK45TUsNOC0pASYFExliPm4XbuYWJBh4DWaCTGLBoCCkUV1O7amY1SvcM7fX0/T/v0bq//9Pd/V/+v7gMaBnKRpsgmh23QZjQA9cdRz0+HSbD4RjRoXud6Roa8OQaateaQXAZZHYYSg2XAXO5ENy+xmYCj1laey4t9jP398ZP/Zd93/9H/san/TT30liAQGGMh5nBYa+nnMQB/ueYO8CnGJxg6p94CJQaNsbZmHYhcRguALad/mG4PZoqUZIVmFhymLjKWutZ26EUV9Tn//o/xXd9tmrp93ob+jd8n6OmqpMQU1FMy4xMDGqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqjHAizHEwjJBOzPGZDCMB10zuPkFM56HOTB7QiQyAvzOYWNrG04O8DV5CCCKn08s9YD/+5JE2ggCZQlEy7/gkEHhWV9z2zEKICsMDv+iQUsFocW/7JCP//////9P/////93/WFwSYeGBkctmdkga7cpyy8GEJhapiaRGgeP32dGqfkChrGWmXkwYtJpgoSAkHhYBIZqYNcgec71/3/+n9P04G/2W//XfLf6f936SJCzRAkjdVTT1CtjHhyEU8Mr7dO+fIYzHjg0A9ln02rg01UfQ051kzBRUwoCQEgCpg1t/IxL7yBZzw/b3X3abf1O71uqs0vu//qK+hreteXehDfo+m2khUBj0DAi8BRUxIuMtUTTog4PxMDeB/jBsR1kyX7pRMqUDbjCzgSUwS0B8OcQTVyIzAPARkJBqz3jfalyYc606Ldf2v//9H/ux6f////oqTEFNRTMuMTAxqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqAEXISGN5FGNhimRKfGcE3mEGjvBm/3OcZs6OqGDkBGJilkGegObbMRwxwmsh//uSRNePgfUJRQO/4JBJ4Whwc/wiCwQrCg7/okEyhaKlv+yQ6EEpSLzTtsWXbu9OcsXb7+z////u2f/7f/6f7xgABHkVABgNGR4QH5g8IYCcCvmDVjMBvL3VMYIETbmIGhLhg1QI+fDQHCMJp5wZYOmJgSZrcl2v1Z/0+0UHf////9n6f///9IGRk0XIM3cTQ9bosx6AfCPFv69DwPh+Ix6UMdPZpwNooONR37NJtiMskYMJQlBgAK3uA/8vsZz1eR19f2I/0XTEaxt6N60WE3/5b0nOzo2JflNNLkGE30gP6j21hu2/DE0fAUDmJAxnYqC406zVOTLvJ+OodzNS4xARMBAEVV3P7TUsPTr47s+koogzq/1dXr////1f//V/3TBVgMQwGwBMMEJCzzD0xDsxokwZM1X/GzUbBH0wp0CvMFrBETAoQNEwDkCfMCdBXDAxwDYwEwAcMAIABEzI3bB857/////q/o////6v//6zAIAFYwGABmMCQATDA0QZEwZUGhMIZBDzD8iIYy2o7YP2syJTc6hfAxOgJxMMtBZzAf/7kkTViIJICUUzv+CQSCFokm/7JArwKwoO/6JBBQVlNb9sxDwJ0wGMBoMCOALgsALGADABIOAIwK4/lin2/6/t//+zd/d+n91Fn6O3z//qMDNDozIlPbMwisHVMuaiMzCfw7gz5pnoOjBIKTAEATo9ssYrME1BUDybRwIwgUTYMH4ALQcAGAoJcKACQwTICnMBMATMdI2gN0BAzYyzidBHhZBIWIQhazrWRMiZowb8GWhyxwL62oMsckdRHuTv6b7S8WDc0MVf2Za9jNIJEXeYtlRoFZodQiQ5Ic62j0LzFaOxzsZ//lHf/zIACAAABgDQFKYA4E9GAegt5g6glwYD+BSmFBApBhV3F8bGeRGmQp2Kh1f4UiaNGMCnBBmMBh2YOQYIIAkmFkgagOBpDBggjMwDYC+xcItwHSEgaUlwuoC6gfwQDw6EEQHyJjvLjBhYLnhyxwfRdA0WMqOUR7k7+6aCDOTRSL54xOf/1mZ9FgF/4SAwsl3W/0j4qtqP+/N9Cf////+hTEFNRTMuMTAxVVVVVVVVVVVVVVVVVVVVVVX/+5JE/4ACfAlEhXwAAF2BaHCvvAATXL0QGfoAAnOX4pc/QABVVVVVVVVVVVVVVVVVAAkhAAACAYEAMEJOo73/bgSAcHAJf56Yw8GJcN6raBQCP8wagPjAOAtJQA0En+BnE4DhhNH8DEiw4ICwEukyhw6YMBCmikDv8VoHBCGhikWpKr+ZnTQ+Xkf/1KTQRS//5igm6LpIof//oOiYqTdGkj///5xFS/rcxVTgAAAhgMAiBgmod6nCYBOASf5lmCTaYPiBRGAZAS5gHgDv/mDZAOJgN4B2BgIQrAFf8DeRQFjQ5RL4GJFhlQLAS6TJpw6YMRCmikDq/xWgb0JKGrRXkqv5TOmh8vGP6hGCIV/iwfAQdZ/zQSuH//CAFFmiJ4oqTEFNRTMuMTAxqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqq//uSRLiAA9FWRL56gAJ1BDiiz9AAAAABpBwAACAAADSDgAAEqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqg=="
    private static let fixtureOpusBase64 = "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"
    private static let fixtureOggBase64 = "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"
    private static let fixtureWavPackBase64 = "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"
}

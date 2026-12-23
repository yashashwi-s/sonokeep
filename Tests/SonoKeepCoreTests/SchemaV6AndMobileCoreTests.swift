import SQLite3
import XCTest
@testable import SonoKeepCore

final class SchemaV6AndMobileCoreTests: XCTestCase {
    private var tempDir: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("SonoKeepV6CoreTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let tempDir {
            try? FileManager.default.removeItem(at: tempDir)
        }
        try super.tearDownWithError()
    }

    // MARK: - 1. Schema v6 Migration, Pre-Migration Backup, Change Log, Peers, Saved Queues & Stats

    func testSchemaV5ToV6MigrationCreatesVerifiedBackupAndNewTables() async throws {
        let dbURL = tempDir.appendingPathComponent("V5Upgrade.sqlite")
        let trackID = UUID()

        // Create a populated v6 DB first, then downgrade schema_version to 5 and drop v6 tables/columns via raw SQLite
        // OR construct an authentic v5 SQLite database directly.
        do {
            let db = try LibraryDatabase(url: dbURL)
            let t = Track(
                id: trackID,
                filePath: "/Music/MilesDavis/SoWhat.flac",
                format: .flac,
                title: "So What",
                artists: ["Miles Davis"],
                album: "Kind of Blue",
                albumArtists: ["Miles Davis"],
                genres: ["Jazz"],
                year: 1959,
                rating: 100,
                playCount: 12,
                isLoved: true
            )
            try await db.upsertTrack(t)
            db.closeSynchronously()
        }

        // Stamp schema_version back to 5 to simulate an on-disk v5 database upgrading to v6
        var raw: OpaquePointer?
        XCTAssertEqual(sqlite3_open_v2(dbURL.path, &raw, SQLITE_OPEN_READWRITE, nil), SQLITE_OK)
        let h = try XCTUnwrap(raw)
        XCTAssertEqual(
            sqlite3_exec(h, "DELETE FROM schema_version; INSERT INTO schema_version(version, applied_at) VALUES (5, 1700000000);", nil, nil, nil),
            SQLITE_OK
        )
        sqlite3_close_v2(h)

        let backupURL = LibraryDatabase.preMigrationBackupURL(for: dbURL, targetVersion: LibraryDatabase.currentSchemaVersion)
        XCTAssertFalse(FileManager.default.fileExists(atPath: backupURL.path))

        // Open via LibraryDatabase -> creates pre-v6 online backup and upgrades to v6
        let upgraded = try LibraryDatabase(url: dbURL)
        defer { upgraded.closeSynchronously() }

        XCTAssertTrue(FileManager.default.fileExists(atPath: backupURL.path), "Pre-v6 backup must exist before upgrading v5 -> v6")
        let healthy = try await upgraded.checkIntegrity(full: true)
        XCTAssertTrue(healthy)

        // Verify backup captured v5 state cleanly
        var bh: OpaquePointer?
        XCTAssertEqual(sqlite3_open_v2(backupURL.path, &bh, SQLITE_OPEN_READONLY, nil), SQLITE_OK)
        defer { if let bh { sqlite3_close_v2(bh) } }
        var verStmt: OpaquePointer?
        XCTAssertEqual(sqlite3_prepare_v2(bh, "SELECT MAX(version) FROM schema_version;", -1, &verStmt, nil), SQLITE_OK)
        XCTAssertEqual(sqlite3_step(verStmt), SQLITE_ROW)
        XCTAssertEqual(sqlite3_column_int(verStmt, 0), 5)
        sqlite3_finalize(verStmt)

        // Verify track survived with v6 fields round-tripping
        try await upgraded.updateTrackContentSHA256(trackID: trackID, sha256: "deadbeef0123456789")
        try await upgraded.updatePlayCountSyncedBaseline(trackID: trackID, baseline: 10)
        let fetched = try await upgraded.fetchTrack(contentSHA256: "deadbeef0123456789")
        XCTAssertEqual(fetched?.id, trackID)
        XCTAssertEqual(fetched?.playCountSyncedBaseline, 10)
        XCTAssertEqual(fetched?.albumReleaseType, .album)

        // Brand-new DB must NOT create a pre-v6 backup
        let freshURL = tempDir.appendingPathComponent("BrandNewV6.sqlite")
        let fresh = try LibraryDatabase(url: freshURL)
        defer { fresh.closeSynchronously() }
        XCTAssertFalse(FileManager.default.fileExists(atPath: LibraryDatabase.preMigrationBackupURL(for: freshURL, targetVersion: LibraryDatabase.currentSchemaVersion).path))
    }

    func testChangeLogSyncPeersSavedQueuesAndPlayHistoryStats() async throws {
        let db = try LibraryDatabase.inMemory()
        let trackA = Track(
            filePath: "/Music/TrackA.flac",
            format: .flac,
            durationSeconds: 240,
            title: "Blue in Green",
            artists: ["Miles Davis"],
            album: "Kind of Blue",
            albumArtists: ["Miles Davis"],
            contentSHA256: "aaa111",
            albumReleaseType: .album
        )
        let trackB = Track(
            filePath: "/Music/TrackB.flac",
            format: .flac,
            durationSeconds: 300,
            title: "Flamenco Sketches",
            artists: ["Miles Davis"],
            album: "Kind of Blue",
            albumArtists: ["Miles Davis"],
            contentSHA256: "bbb222",
            albumReleaseType: .album
        )
        try await db.upsertTracks([trackA, trackB])
        let seqAfterInsert = try await db.latestChangeLogSeq()
        XCTAssertGreaterThanOrEqual(seqAfterInsert, 2)

        // Rating, loved, play, playlist mutations all record compact change_log rows
        try await db.setRating(trackID: trackA.id, rating: 80)
        try await db.setLoved(trackID: trackA.id, isLoved: true)
        try await db.recordPlay(trackID: trackA.id, completed: true, durationPlayed: 240)
        try await db.recordPlay(trackID: trackA.id, completed: true, durationPlayed: 230)
        try await db.recordPlay(trackID: trackB.id, completed: true, durationPlayed: 300)

        let playlist = ManualPlaylist(name: "Late Night Jazz", trackIDs: [trackA.id, trackB.id])
        try await db.upsertManualPlaylist(playlist)

        let deltaEntries = try await db.fetchChangeLog(afterSeq: seqAfterInsert)
        XCTAssertTrue(deltaEntries.contains(where: { $0.op == .rating && $0.entityID == trackA.id.uuidString }))
        XCTAssertTrue(deltaEntries.contains(where: { $0.op == .loved && $0.entityID == trackA.id.uuidString }))
        XCTAssertTrue(deltaEntries.contains(where: { $0.op == .playDelta && $0.entityID == trackA.id.uuidString }))
        XCTAssertTrue(deltaEntries.contains(where: { $0.op == .playlistMutation && $0.entityType == .manualPlaylist }))

        // Verify monotonic rating_updated_at & loved_updated_at persisted
        let reloadedA = try await db.fetchTrack(id: trackA.id)
        XCTAssertNotNil(reloadedA?.ratingUpdatedAt)
        XCTAssertNotNil(reloadedA?.lovedUpdatedAt)

        // Sync peers CRUD + applied batch idempotency
        let scope = SyncScopeConfiguration(
            albumKeys: [AlbumGrouper.canonicalAlbumKey(for: trackA)],
            includeMostPlayedCount: 50,
            spaceLimitBytes: 16 * 1024 * 1024 * 1024,
            saveSpaceTranscodeAAC256: true,
            keepScreenAwakeWhileSyncing: true,
            allowOvernightChargingTopUp: true
        )
        let peer = SyncPeerRecord(
            peerID: "iphone-16-pro-01",
            displayName: "Yash's iPhone",
            deviceModel: "iPhone17,1",
            lastInSeq: 3,
            lastOutSeq: seqAfterInsert,
            scope: scope
        )
        try await db.upsertSyncPeer(peer)
        let batchID = UUID()
        let firstRecord = try await db.recordAppliedSyncBatch(peerID: peer.peerID, batchID: batchID)
        let dupRecord = try await db.recordAppliedSyncBatch(peerID: peer.peerID, batchID: batchID)
        XCTAssertTrue(firstRecord)
        XCTAssertFalse(dupRecord)

        let loadedPeer = try await db.fetchSyncPeer(peerID: peer.peerID)
        XCTAssertEqual(loadedPeer?.displayName, "Yash's iPhone")
        XCTAssertEqual(loadedPeer?.appliedBatchIDs, [batchID])
        XCTAssertEqual(loadedPeer?.scope.saveSpaceTranscodeAAC256, true)

        // Saved queues CRUD (Musicolet-style multiple queues)
        let queue1 = SavedQueue(name: "Commute", trackIDs: [trackA.id, trackB.id], currentIndex: 1, currentPositionSeconds: 42.5)
        let queue2 = SavedQueue(name: "Vinyl Rip Session", trackIDs: [trackB.id], currentIndex: 0, currentPositionSeconds: 0)
        try await db.upsertSavedQueue(queue1)
        try await db.upsertSavedQueue(queue2)
        let queues = try await db.fetchSavedQueues()
        XCTAssertEqual(queues.count, 2)
        let fetchedQ1 = try await db.fetchSavedQueue(id: queue1.id)
        XCTAssertEqual(fetchedQ1?.currentIndex, 1)
        XCTAssertEqual(fetchedQ1?.currentPositionSeconds ?? 0, 42.5, accuracy: 0.01)
        try await db.deleteSavedQueue(id: queue2.id)
        let remainingQueues = try await db.fetchSavedQueues()
        XCTAssertEqual(remainingQueues.count, 1)

        // Play history listening stats
        let stats = try await db.fetchListeningStats()
        XCTAssertEqual(stats.totalPlays, 3)
        XCTAssertEqual(stats.uniqueTrackCount, 2)
        XCTAssertEqual(stats.totalDurationSeconds, 770.0, accuracy: 0.1)
        XCTAssertEqual(stats.topTracks.first?.trackID, trackA.id)
        XCTAssertEqual(stats.topTracks.first?.playCount, 2)
        XCTAssertEqual(stats.topArtists.first?.artist, "Miles Davis")
    }

    // MARK: - 2. AlbumGrouper (Multi-Disc, Normalization, AlbumArtist, Release Classification)

    func testAlbumGrouperUnifiesMultiDiscWhitespaceCaseAndAlbumArtist() {
        let tracks: [Track] = [
            // Multi-disc album with messy casing, extra whitespace, guest artist, and (Disc N) suffix
            Track(filePath: "/m/w1.flac", durationSeconds: 200, title: "In the Flesh?", artists: ["Pink Floyd"], album: "The Wall (Disc 1)", albumArtists: ["Pink Floyd"], trackNumber: 1, discNumber: 1, discTotal: 2, year: 1979),
            Track(filePath: "/m/w2.flac", durationSeconds: 220, title: "Another Brick", artists: ["Pink Floyd feat. Children Choir"], album: "  the   wall  (disc 1) ", albumArtists: ["  pink floyd "], trackNumber: 5, discNumber: 1, discTotal: 2, year: 1979),
            Track(filePath: "/m/w3.flac", durationSeconds: 380, title: "Comfortably Numb", artists: ["Pink Floyd"], album: "The Wall [CD 2]", albumArtists: ["Pink Floyd"], trackNumber: 6, discNumber: 2, discTotal: 2, year: 1979),
            // Compilation with different track artists
            Track(filePath: "/m/c1.flac", durationSeconds: 210, title: "Track 1", artists: ["Artist One"], album: "Drive Soundtrack", trackNumber: 1, year: 2011, isCompilation: true),
            Track(filePath: "/m/c2.flac", durationSeconds: 190, title: "Track 2", artists: ["Artist Two"], album: "drive  soundtrack", trackNumber: 2, year: 2011, isCompilation: true),
            // Single (title cue + 1 track)
            Track(filePath: "/m/s1.flac", durationSeconds: 215, title: "Midnight City", artists: ["M83"], album: "Midnight City (Single)", albumArtists: ["M83"], trackNumber: 1, year: 2011),
            // EP (4 tracks, 16 min)
            Track(filePath: "/m/e1.flac", durationSeconds: 240, title: "EP 1", artists: ["Burial"], album: "Rival Dealer (EP)", albumArtists: ["Burial"], trackNumber: 1, year: 2013),
            Track(filePath: "/m/e2.flac", durationSeconds: 240, title: "EP 2", artists: ["Burial"], album: "Rival Dealer (EP)", albumArtists: ["Burial"], trackNumber: 2, year: 2013),
            Track(filePath: "/m/e3.flac", durationSeconds: 240, title: "EP 3", artists: ["Burial"], album: "Rival Dealer (EP)", albumArtists: ["Burial"], trackNumber: 3, year: 2013),
            Track(filePath: "/m/e4.flac", durationSeconds: 240, title: "EP 4", artists: ["Burial"], album: "Rival Dealer (EP)", albumArtists: ["Burial"], trackNumber: 4, year: 2013)
        ]

        let grouped = AlbumGrouper.group(tracks: tracks)
        XCTAssertEqual(grouped.count, 4, "Should produce exactly 4 unified releases without splits")

        let wall = grouped.first { $0.albumArtist.lowercased() == "pink floyd" }
        XCTAssertNotNil(wall)
        XCTAssertEqual(wall?.title, "The Wall")
        XCTAssertEqual(wall?.discCount, 2)
        XCTAssertEqual(wall?.trackCount, 3)
        XCTAssertEqual(wall?.releaseType, .album, "Multi-disc album must never split or misclassify as single/EP")
        XCTAssertEqual(wall?.tracks.map(\.title), ["In the Flesh?", "Another Brick", "Comfortably Numb"])

        let comp = grouped.first { $0.releaseType == .compilation }
        XCTAssertEqual(comp?.albumArtist, "Various Artists")
        XCTAssertEqual(comp?.trackCount, 2)

        let single = grouped.first { $0.albumArtist == "M83" }
        XCTAssertEqual(single?.releaseType, .single)

        let ep = grouped.first { $0.albumArtist == "Burial" }
        XCTAssertEqual(ep?.releaseType, .ep)
    }

    // MARK: - 3. Fuzzy Mobile Search (Diacritics, Leading "The", Typos, Lyrics & <16 ms at 50k Tracks)

    func testFuzzyLibrarySearchHandlesDiacriticsPunctuationLeadingTheTyposAndLyrics() async throws {
        let t1 = Track(
            filePath: "/m/1.flac",
            lyricsPlain: "Is this the real life? Is this just fantasy?\nCaught in a landslide, no escape from reality",
            title: "Bohemian Rhapsody",
            artists: ["Queen"],
            album: "A Night at the Opera",
            albumArtists: ["Queen"],
            composers: ["Freddie Mercury"]
        )
        let t2 = Track(
            filePath: "/m/2.flac",
            title: "Hyperballad",
            artists: ["Björk"],
            album: "Post",
            albumArtists: ["Björk"]
        )
        let t3 = Track(
            filePath: "/m/3.flac",
            title: "Come Together",
            artists: ["The Beatles"],
            album: "Abbey Road",
            albumArtists: ["The Beatles"]
        )
        let t4 = Track(
            filePath: "/m/4.flac",
            title: "Symphony No. 9",
            artists: ["Berlin Philharmonic"],
            album: "Beethoven: Symphonies",
            albumArtists: ["Herbert von Karajan"],
            composers: ["Ludwig van Beethoven"]
        )
        let t5 = Track(
            filePath: "/m/5.flac",
            title: "Back in Black",
            artists: ["AC/DC"],
            album: "Back in Black",
            albumArtists: ["AC/DC"]
        )
        let t6 = Track(
            filePath: "/m/6.flac",
            title: "What's the Frequency, Kenneth?",
            artists: ["R.E.M."],
            album: "Monster",
            albumArtists: ["R.E.M."]
        )
        let pl = ManualPlaylist(name: "Late Night Acoustic", trackIDs: [t1.id, t2.id])

        let index = FuzzyLibrarySearchIndex(tracks: [t1, t2, t3, t4, t5, t6], manualPlaylists: [pl])

        // Diacritic folding
        let bjork = index.search(query: "Bjork")
        XCTAssertEqual(bjork.artists.first?.name, "Björk")
        XCTAssertEqual(bjork.songs.first?.trackID, t2.id)

        // Leading "the " stripping
        let beatles = index.search(query: "Beatles")
        XCTAssertEqual(beatles.artists.first?.name, "The Beatles")

        // Punctuation stripping (slash, periods/initialisms, apostrophes)
        let acdc = index.search(query: "AC DC")
        XCTAssertEqual(acdc.artists.first?.name, "AC/DC")

        let remDot = index.search(query: "R.E.M.")
        XCTAssertEqual(remDot.artists.first?.name, "R.E.M.")
        let remPlain = index.search(query: "REM")
        XCTAssertEqual(remPlain.artists.first?.name, "R.E.M.")
        let whats = index.search(query: "Whats the Frequency")
        XCTAssertEqual(whats.songs.first?.trackID, t6.id)

        // Typo tolerance (<= 2 edits for >=6 chars)
        let typoSong = index.search(query: "Bohemian Rapsody")
        XCTAssertEqual(typoSong.songs.first?.trackID, t1.id)

        let typoComposer = index.search(query: "Bethoven")
        XCTAssertEqual(typoComposer.composers.first?.name, "Ludwig van Beethoven")

        // Playlist search with typo
        let typoPlaylist = index.search(query: "Acoustik")
        XCTAssertEqual(typoPlaylist.playlists.first?.playlistID, pl.id)

        // Lyrics search with snippet
        let lyricsRes = index.search(query: "landslide")
        XCTAssertEqual(lyricsRes.lyricsMatches.first?.trackID, t1.id)
        XCTAssertTrue(lyricsRes.lyricsMatches.first?.matchedLyricSnippet?.contains("landslide") == true)

        // SQLite-backed fuzzySearch also finds tracks, playlists, and lyrics
        let db = try LibraryDatabase.inMemory()
        try await db.upsertTracks([t1, t2, t3, t4, t5])
        try await db.upsertManualPlaylist(pl)
        let dbSearch = try await db.fuzzySearch(query: "landslide")
        XCTAssertEqual(dbSearch.lyricsMatches.first?.trackID, t1.id)
        let dbTypo = try await db.fuzzySearch(query: "Bohemian Rapsody")
        XCTAssertEqual(dbTypo.songs.first?.trackID, t1.id)
    }

    func testSavedQueuePlaybackDoesNotUndoRenameOrDeletion() async throws {
        let db = try LibraryDatabase.inMemory()
        let trackID = UUID()
        var queue = SavedQueue(name: "First", trackIDs: [trackID, UUID(), trackID])
        try await db.upsertSavedQueue(queue)
        let didRename = try await db.renameSavedQueue(id: queue.id, to: "Evening")
        XCTAssertTrue(didRename)
        queue.currentIndex = 2
        queue.currentPositionSeconds = 27
        let didSave = try await db.updateSavedQueuePlayback(queue)
        XCTAssertTrue(didSave)
        let stored = try await db.fetchSavedQueue(id: queue.id)
        XCTAssertEqual(stored?.name, "Evening")
        XCTAssertEqual(stored?.trackIDs, queue.trackIDs)
        XCTAssertEqual(stored?.currentIndex, 2)
        XCTAssertEqual(stored?.currentPositionSeconds, 27)
        try await db.deleteSavedQueue(id: queue.id)
        let lateSave = try await db.updateSavedQueuePlayback(queue)
        let lateRename = try await db.renameSavedQueue(id: queue.id, to: "Too late")
        XCTAssertFalse(lateSave)
        XCTAssertFalse(lateRename)
        let missing = try await db.fetchSavedQueue(id: queue.id)
        XCTAssertNil(missing)
    }

    func testSearchUsesNavigableAlbumsAndSeparatesArtistsFromSongTitles() async throws {
        let db = try LibraryDatabase.inMemory()
        var first = Track(filePath: "/1.flac", format: .flac, title: "Morning Light",
                          artists: ["The Players"], album: "Quiet Harbor (Disc 1)")
        var second = Track(filePath: "/2.flac", format: .flac, title: "Harbor Night",
                           artists: ["The Players"], album: "Quiet Harbor (Disc 2)")
        first.albumArtists = ["Björk"]
        second.albumArtists = ["Björk"]
        let tracks = [first, second]
        try await db.upsertTracks(tracks)
        let grouped = AlbumGrouper.group(tracks: tracks)
        XCTAssertEqual(grouped.count, 1)
        let dbIndex = try await db.buildFuzzySearchIndex(groupedAlbums: grouped)
        for index in [dbIndex, FuzzyLibrarySearchIndex(tracks: tracks)] {
            let albums = index.search(query: "quiet harbor")
            XCTAssertEqual(albums.albums.map(\.albumKey), grouped.map(\.id))
            XCTAssertTrue(albums.songs.isEmpty)
            let artist = index.search(query: "bjork")
            XCTAssertEqual(artist.artists.first?.normalizedKey, "björk")
            XCTAssertEqual(artist.artists.first?.trackCount, 2)
            XCTAssertEqual(index.search(query: "players morning").songs.first?.trackID, first.id)
            for query in ["harbr nite", "harbor nite", "harbr night"] {
                XCTAssertEqual(index.search(query: query).songs.map(\.trackID), [second.id])
            }
        }
    }

    func testFuzzyLibrarySearchRunsUnder16msOn50000Tracks() {
        let count = 50_000
        var records: [FuzzyTrackRecord] = []
        records.reserveCapacity(count)

        let artists = (0..<2_000).map { "Artist Band \($0)" }
        let composers = (0..<500).map { "Composer Ensemble \($0)" }
        for i in 0..<count {
            let albumIdx = i / 10
            records.append(FuzzyTrackRecord(
                id: UUID(),
                title: "Track Movement \(i) Opus \(albumIdx)",
                artist: artists[albumIdx % artists.count],
                album: "Album Volume \(albumIdx)",
                albumArtist: artists[albumIdx % artists.count],
                composers: [composers[albumIdx % composers.count]],
                lyricsText: (i % 50 == 0) ? "Whispering echoes across the midnight harbor \(i)" : nil
            ))
        }
        // Inject specific needles
        let needleID = UUID()
        records[37_421] = FuzzyTrackRecord(
            id: needleID,
            title: "Paranoid Android",
            artist: "Radiohead",
            album: "OK Computer",
            albumArtist: "Radiohead",
            composers: ["Thom Yorke", "Jonny Greenwood"],
            lyricsText: "Ambition makes you look pretty ugly kicking squealing Gucci little piggy"
        )

        let index = FuzzyLibrarySearchIndex(
            tracks: records,
            playlists: [FuzzyPlaylistRecord(id: UUID(), name: "Evening Classics", isSmart: false)]
        )

        // Warm-up query
        _ = index.search(query: "Radiohead")

        let queries = ["Radiehead", "Paraniod Androyd", "OK Compter", "squealing"]
        for q in queries {
            let res = index.search(query: q, limitPerCategory: 20)
            XCTAssertTrue(
                res.songs.contains(where: { $0.trackID == needleID })
                    || res.albums.contains(where: { $0.album == "OK Computer" })
                    || res.artists.contains(where: { $0.name == "Radiohead" })
                    || res.lyricsMatches.contains(where: { $0.trackID == needleID }),
                "Expected needle hit for fuzzy query '\(q)'"
            )
            // Another program can slow one run down, so the fastest of five counts. GitHub's Intel Macs are older and slower.
            var fastest = res.elapsedMilliseconds
            for _ in 0..<4 {
                fastest = min(fastest, index.search(query: q, limitPerCategory: 20).elapsedMilliseconds)
            }
            let isCI = ProcessInfo.processInfo.environment["CI"] != nil
            XCTAssertLessThan(
                fastest,
                isCI ? 32.0 : 16.0,
                "50,000-track fuzzy search for '\(q)' took \(fastest) ms (target < 16 ms)"
            )
        }
    }

    // MARK: - 4. SyncMergeEngine (Idempotent Play Deltas, LWW Ratings/Loved, Playlist Merge, Tag Policies, Deletions)

    func testSyncMergeEngineIdempotentPlayDeltasAndLWWAndPlaylistsAndTagsAndDeletions() {
        let trackID = UUID()
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)
        let t1 = Date(timeIntervalSince1970: 1_700_000_100)
        let t2 = Date(timeIntervalSince1970: 1_700_000_200)

        let baseTrack = Track(
            id: trackID,
            filePath: "/Music/Song.flac",
            format: .flac,
            title: "Original Title",
            artists: ["Miles Davis"],
            album: "Kind of Blue",
            rating: 60,
            playCount: 10,
            skipCount: 1,
            lastPlayed: t0,
            isLoved: false,
            ratingUpdatedAt: t0,
            lovedUpdatedAt: t0,
            tagsUpdatedAt: t0
        )

        // 1. Idempotent play count deltas via batchID
        let batch = SyncPlayDeltaBatch(
            batchID: UUID(),
            originDeviceID: "iphone-1",
            entries: [SyncPlayCountDelta(trackID: trackID, playCountDelta: 3, skipCountDelta: 1, lastPlayed: t1)]
        )
        let first = SyncMergeEngine.mergePlayDeltas(tracks: [trackID: baseTrack], batch: batch, appliedBatchIDs: [])
        XCTAssertFalse(first.wasDuplicateBatch)
        XCTAssertEqual(first.updatedTracks[trackID]?.playCount, 13)
        XCTAssertEqual(first.updatedTracks[trackID]?.skipCount, 2)
        XCTAssertEqual(first.updatedTracks[trackID]?.lastPlayed, t1)

        // Reapplying exact same batchID MUST be a guaranteed no-op (zero double counting)
        let retry = SyncMergeEngine.mergePlayDeltas(
            tracks: [trackID: first.updatedTracks[trackID]!],
            batch: batch,
            appliedBatchIDs: first.appliedBatchIDs
        )
        XCTAssertTrue(retry.wasDuplicateBatch)
        XCTAssertTrue(retry.updatedTracks.isEmpty)
        XCTAssertEqual(retry.totalPlaysAdded, 0)

        // 2. LWW Ratings & Loved
        let staleRating = SyncRatingUpdate(trackID: trackID, rating: 20, updatedAt: Date(timeIntervalSince1970: 1_699_999_999), originDeviceID: "iphone-1")
        let staleRes = SyncMergeEngine.mergeRating(localRating: 60, localUpdatedAt: t0, localOriginDeviceID: "mac-1", incoming: staleRating)
        XCTAssertEqual(staleRes.rating, 60)
        XCTAssertFalse(staleRes.didChange)

        let newerRating = SyncRatingUpdate(trackID: trackID, rating: 100, updatedAt: t1, originDeviceID: "iphone-1")
        let newerRes = SyncMergeEngine.mergeRating(localRating: 60, localUpdatedAt: t0, localOriginDeviceID: "mac-1", incoming: newerRating)
        XCTAssertEqual(newerRes.rating, 100)
        XCTAssertTrue(newerRes.didChange)

        let lovedRes = SyncMergeEngine.mergeLoved(
            localIsLoved: false,
            localUpdatedAt: t0,
            localOriginDeviceID: "mac-1",
            incoming: SyncLovedUpdate(trackID: trackID, isLoved: true, updatedAt: t1, originDeviceID: "iphone-1")
        )
        XCTAssertTrue(lovedRes.isLoved)
        XCTAssertTrue(lovedRes.didChange)

        // 3. Playlist entry-level merge with tombstones (concurrent edits never wipe!)
        let plID = UUID()
        let eShared = UUID()
        let eRemovedOnPhone = UUID()
        let eAddedOnMac = UUID()
        let eAddedOnPhone = UUID()
        let tid1 = UUID(), tid2 = UUID(), tid3 = UUID(), tid4 = UUID()

        let macPlaylist = SyncPlaylistSnapshot(
            playlistID: plID,
            name: "Road Trip",
            metadataUpdatedAt: t0,
            originDeviceID: "mac-1",
            entries: [
                SyncPlaylistEntry(entryID: eShared, trackID: tid1, orderKey: 1.0, addedAt: t0, updatedAt: t0, originDeviceID: "mac-1"),
                SyncPlaylistEntry(entryID: eRemovedOnPhone, trackID: tid2, orderKey: 2.0, addedAt: t0, updatedAt: t0, originDeviceID: "mac-1"),
                SyncPlaylistEntry(entryID: eAddedOnMac, trackID: tid3, orderKey: 3.0, addedAt: t1, updatedAt: t1, originDeviceID: "mac-1")
            ]
        )
        let phonePlaylist = SyncPlaylistSnapshot(
            playlistID: plID,
            name: "Road Trip 2026",
            metadataUpdatedAt: t2,
            originDeviceID: "iphone-1",
            entries: [
                SyncPlaylistEntry(entryID: eShared, trackID: tid1, orderKey: 10.0, addedAt: t0, updatedAt: t2, originDeviceID: "iphone-1"),
                SyncPlaylistEntry(entryID: eRemovedOnPhone, trackID: tid2, orderKey: 2.0, addedAt: t0, updatedAt: t0, deletedAt: t1, originDeviceID: "iphone-1"),
                SyncPlaylistEntry(entryID: eAddedOnPhone, trackID: tid4, orderKey: 4.0, addedAt: t1, updatedAt: t1, originDeviceID: "iphone-1")
            ]
        )

        let mergedPL = SyncMergeEngine.mergePlaylist(local: macPlaylist, remote: phonePlaylist)
        XCTAssertEqual(mergedPL.name, "Road Trip 2026")
        // tid2 removed by tombstone, tid3 (Mac) + tid4 (Phone) + reordered tid1 (orderKey 10.0) ALL survive!
        XCTAssertEqual(mergedPL.liveTrackIDs, [tid3, tid4, tid1])

        // 4. Mobile tag edit under Mac Read-Only vs Safe Tag Writing policy
        let tagEdit = SyncTrackTagEdit(
            trackID: trackID,
            userEditedFields: [TrackMetadataField.title.rawValue, TrackMetadataField.year.rawValue],
            updatedAt: t2,
            originDeviceID: "iphone-1",
            title: "Edited On iPhone",
            year: 1960
        )
        let readOnlyOutcome = SyncMergeEngine.mergeTagEdit(
            local: baseTrack,
            localOriginDeviceID: "mac-1",
            incoming: tagEdit,
            writePolicy: .neverModifyFiles
        )
        XCTAssertTrue(readOnlyOutcome.didChange)
        XCTAssertFalse(readOnlyOutcome.shouldWriteToAudioFile, "Read-only policy must NEVER write to audio files")
        XCTAssertEqual(readOnlyOutcome.mergedTrack.title, "Edited On iPhone")
        XCTAssertEqual(readOnlyOutcome.mergedTrack.year, 1960)
        XCTAssertTrue(readOnlyOutcome.mergedTrack.userEditedFields.contains(TrackMetadataField.title.rawValue))

        let safeWriteOutcome = SyncMergeEngine.mergeTagEdit(
            local: baseTrack,
            localOriginDeviceID: "mac-1",
            incoming: tagEdit,
            writePolicy: .canWriteTags
        )
        XCTAssertTrue(safeWriteOutcome.didChange)
        XCTAssertTrue(safeWriteOutcome.shouldWriteToAudioFile, "Safe Tag Writing policy must allow file write")
        XCTAssertTrue(safeWriteOutcome.mergedTrack.userEditedFields.contains(TrackMetadataField.title.rawValue))

        // 4b. Disjoint concurrent tag edits preserve BOTH edits regardless of delivery order under both policies
        let editTitleEarlier = SyncTrackTagEdit(
            trackID: trackID,
            userEditedFields: [TrackMetadataField.title.rawValue],
            updatedAt: t1,
            originDeviceID: "peer-a",
            title: "Peer A Title"
        )
        let editCommentLater = SyncTrackTagEdit(
            trackID: trackID,
            userEditedFields: [TrackMetadataField.comment.rawValue],
            updatedAt: t2,
            originDeviceID: "peer-b",
            comment: "Peer B Note"
        )
        for policy in [TagWritePolicy.neverModifyFiles, TagWritePolicy.canWriteTags] {
            // Order A -> B
            let ab1 = SyncMergeEngine.mergeTagEdit(local: baseTrack, localOriginDeviceID: "mac-1", incoming: editTitleEarlier, writePolicy: policy)
            let ab2 = SyncMergeEngine.mergeTagEdit(local: ab1.mergedTrack, localOriginDeviceID: "mac-1", incoming: editCommentLater, writePolicy: policy)
            // Order B -> A
            let ba1 = SyncMergeEngine.mergeTagEdit(local: baseTrack, localOriginDeviceID: "mac-1", incoming: editCommentLater, writePolicy: policy)
            let ba2 = SyncMergeEngine.mergeTagEdit(local: ba1.mergedTrack, localOriginDeviceID: "mac-1", incoming: editTitleEarlier, writePolicy: policy)

            XCTAssertEqual(ab2.mergedTrack.title, "Peer A Title")
            XCTAssertEqual(ab2.mergedTrack.comment, "Peer B Note")
            XCTAssertEqual(ba2.mergedTrack.title, "Peer A Title")
            XCTAssertEqual(ba2.mergedTrack.comment, "Peer B Note")
            XCTAssertEqual(ab2.mergedTrack.tagsUpdatedAt, t2)
            XCTAssertEqual(ba2.mergedTrack.tagsUpdatedAt, t2)
            XCTAssertEqual(ab2.mergedTrack.userEditedFields, ba2.mergedTrack.userEditedFields)
        }

        // 4c. Per-field LWW batch merge converges identically across all 6 permutations of overlapping + disjoint edits
        let t3 = Date(timeIntervalSince1970: 1_700_000_300)
        let editTitleMid = SyncTrackTagEdit(
            trackID: trackID,
            userEditedFields: [TrackMetadataField.title.rawValue],
            updatedAt: t2,
            originDeviceID: "peer-c",
            title: "Winning Title"
        )
        let editCommentLatest = SyncTrackTagEdit(
            trackID: trackID,
            userEditedFields: [TrackMetadataField.comment.rawValue],
            updatedAt: t3,
            originDeviceID: "peer-b",
            comment: "Latest Comment"
        )
        let permutations: [[SyncTrackTagEdit]] = [
            [editTitleEarlier, editTitleMid, editCommentLatest],
            [editTitleEarlier, editCommentLatest, editTitleMid],
            [editTitleMid, editTitleEarlier, editCommentLatest],
            [editTitleMid, editCommentLatest, editTitleEarlier],
            [editCommentLatest, editTitleEarlier, editTitleMid],
            [editCommentLatest, editTitleMid, editTitleEarlier]
        ]
        for perm in permutations {
            let outcome = SyncMergeEngine.mergeTagEdits(
                base: baseTrack,
                baseOriginDeviceID: "mac-1",
                edits: perm,
                writePolicy: .neverModifyFiles
            )
            XCTAssertEqual(outcome.mergedTrack.title, "Winning Title")
            XCTAssertEqual(outcome.mergedTrack.comment, "Latest Comment")
            XCTAssertEqual(outcome.mergedTrack.tagsUpdatedAt, t3)
        }

        // 5. Explicit-consent deletion policy (zero silent deletes)
        let keepID = UUID()
        let missingUnconsented = UUID()
        let missingConsented = UUID()
        let deletionDecision = SyncMergeEngine.evaluateDeletions(
            localTrackIDs: [keepID, missingUnconsented, missingConsented],
            remotePresentTrackIDs: [keepID],
            explicitlyConsentedDeletions: [missingConsented]
        )
        XCTAssertEqual(deletionDecision.allowedToDelete, [missingConsented])
        XCTAssertEqual(deletionDecision.protectedFromSilentDelete, [missingUnconsented])
    }

    // MARK: - 5. MobileExperienceModels (Home Sections, Per-Route EQ, Supporter Cosmetics, Scope, Formats)

    func testMobileExperienceModelsAndFormatSupportPolicy() throws {
        // Home sections
        var home = HomeSectionConfig.default
        let smartID = UUID()
        home.addSmartPlaylist(id: smartID, title: "5-Star Hi-Res")
        home.addGenre("Jazz")
        home.setVisible(.mostPlayed, visible: false)
        XCTAssertFalse(home.visibleSections.contains(where: { $0.kind == .mostPlayed }))
        XCTAssertTrue(home.visibleSections.contains(where: { $0.kind == .smartPlaylist(smartID) }))
        XCTAssertTrue(home.visibleSections.contains(where: { $0.kind == .genre("Jazz") }))

        // Per-route EQ store
        var eqStore = PerRouteEQStore()
        let airPodsEQ = EQSettings(isEnabled: true, presetID: "bass", preampDb: -2.0, graphicGainsDb: [3, 2, 1, 0, 0, 0, 0, 1, 2, 2])
        eqStore.setSettings(airPodsEQ, for: .airPods)
        XCTAssertEqual(eqStore.settings(for: .airPods).presetID, "bass")
        XCTAssertEqual(eqStore.settings(for: .carPlay), .flat)
        let encodedEQ = try JSONEncoder().encode(eqStore)
        let decodedEQ = try JSONDecoder().decode(PerRouteEQStore.self, from: encodedEQ)
        XCTAssertEqual(decodedEQ, eqStore)

        // Supporter cosmetics ONLY: zero functional features gated, 5 free accents match Mac
        XCTAssertEqual(CosmeticPreferences.freeAccents, SKAccentColor.allCases)
        XCTAssertEqual(CosmeticPreferences.freeAccents.count, 5)
        XCTAssertEqual(SupporterProduct.productID, "audio.sonokeep.supporter")
        XCTAssertEqual(SupporterProduct.referencePriceUSD, Decimal(string: "19.99")!)
        XCTAssertTrue(SupporterProduct.isFamilyShareable)
        for feature in MobileFunctionalFeature.allCases {
            XCTAssertTrue(CosmeticPreferences.isFeatureFree(feature), "Functional feature \(feature) must always be free")
        }

        let cosmetics = CosmeticPreferences(
            freeTheme: .braunPaper,
            freeAccent: .vermilion,
            supporterTheme: .midnightOLED,
            supporterAccent: .amber,
            appIcon: .reelToReel,
            nowPlayingStyle: .vinylDisc
        )
        XCTAssertNil(cosmetics.activeSupporterTheme(entitlement: .free))
        XCTAssertEqual(cosmetics.effectiveAppIcon(entitlement: .free), .standard)
        XCTAssertEqual(cosmetics.effectiveNowPlayingStyle(entitlement: .free), .standard)

        let paid = SupporterEntitlement(isSupporter: true, purchasedAt: Date(), transactionID: "tx-1", isFamilyShared: true)
        XCTAssertEqual(cosmetics.activeSupporterTheme(entitlement: paid), .midnightOLED)
        XCTAssertEqual(cosmetics.activeSupporterAccent(entitlement: paid), .amber)
        XCTAssertEqual(cosmetics.effectiveAppIcon(entitlement: paid), .reelToReel)
        XCTAssertEqual(cosmetics.effectiveNowPlayingStyle(entitlement: paid), .vinylDisc)

        // Mobile format support table: 12 supported formats (including pure-Swift DSD-to-PCM), explicit refusal of WMA
        let expectedSupported: [AudioFormat] = [.flac, .alac, .aac, .mp3, .wav, .aiff, .ogg, .opus, .wavpack, .ape, .dsf, .dff]
        for fmt in expectedSupported {
            XCTAssertTrue(SupportedMobileFormats.evaluate(format: fmt).isSupported, "\(fmt) must be supported on mobile")
        }
        for ext in ["wma"] {
            let decision = SupportedMobileFormats.evaluate(fileExtension: ext)
            XCTAssertFalse(decision.isSupported, ".\(ext) must be refused on mobile")
            XCTAssertNotNil(decision.refusalReason)
            XCTAssertFalse(decision.refusalReason?.isEmpty ?? true)
        }
    }

    func testWaveG2FuzzySearchEvaluatesSongAndAlbumFiltersBeforeCandidateCaps() {
        // Build 350 matching songs (>220 candidate cap) where only indices 310...315 match the active filter.
        var records: [FuzzyTrackRecord] = []
        var eligibleIDs = Set<UUID>()
        var eligibleAlbumKeys = Set<String>()
        for i in 0..<350 {
            let id = UUID()
            let isEligible = (i >= 310 && i <= 315)
            let albumTitle = "Midnight Echo Volume \(i)"
            if isEligible {
                eligibleIDs.insert(id)
                let key = "\(AlbumGrouper.normalizeGroupingToken("Studio Artist"))|\(AlbumGrouper.normalizeGroupingToken(albumTitle))"
                eligibleAlbumKeys.insert(key)
            }
            records.append(FuzzyTrackRecord(
                id: id,
                title: "Midnight Echo Track \(i)",
                artist: "Studio Artist",
                album: albumTitle,
                albumArtist: "Studio Artist",
                lyricsText: "Walking through the midnight echo number \(i)"
            ))
        }

        let index = FuzzyLibrarySearchIndex(tracks: records)
        let filtered = index.search(
            query: "midnight echo",
            limitPerCategory: 25,
            songFilter: { eligibleIDs.contains($0) },
            albumFilter: { eligibleAlbumKeys.contains($0) }
        )

        XCTAssertEqual(Set(filtered.songs.map(\.trackID)), eligibleIDs, "Pre-cap songFilter must return all 6 eligible matches beyond the 220-song candidate cap")
        XCTAssertEqual(Set(filtered.albums.map(\.albumKey)), eligibleAlbumKeys, "Pre-cap albumFilter must return all 6 eligible albums beyond the 150-album candidate cap")
        XCTAssertEqual(Set(filtered.lyricsMatches.map(\.trackID)), eligibleIDs, "Pre-cap songFilter must also preserve eligible lyric matches beyond the 150-lyric candidate cap")
    }

    func testClassicalEditsFromThePhoneReachTheMac() throws {
        let id = UUID()
        var mac = Track(id: id, filePath: "/Music/a.flac", title: "Allegro")
        mac.work = "Old work"
        mac.orchestra = "Old orchestra"
        let edit = SyncTrackTagEdit(
            trackID: id,
            userEditedFields: ["work", "movement", "movementNumber", "movementTotal", "conductor", "orchestra"],
            updatedAt: Date(),
            originDeviceID: "phone",
            work: "Symphony No. 9",
            movement: "Allegro ma non troppo",
            movementNumber: 1,
            movementTotal: 4,
            conductors: ["Clara Hoffmann"],
            orchestra: nil
        )
        let received = try JSONDecoder().decode(SyncTrackTagEdit.self, from: JSONEncoder().encode(edit))
        let outcome = SyncMergeEngine.mergeTagEdit(
            local: mac, localOriginDeviceID: "mac", incoming: received, writePolicy: .neverModifyFiles
        )
        XCTAssertEqual(outcome.mergedTrack.work, "Symphony No. 9")
        XCTAssertEqual(outcome.mergedTrack.movement, "Allegro ma non troppo")
        XCTAssertEqual(outcome.mergedTrack.movementNumber, 1)
        XCTAssertEqual(outcome.mergedTrack.movementTotal, 4)
        XCTAssertEqual(outcome.mergedTrack.conductors, ["Clara Hoffmann"])
        XCTAssertNil(outcome.mergedTrack.orchestra, "Clearing a field is an edit too")
        XCTAssertEqual(outcome.appliedFields, edit.userEditedFields)
        XCTAssertEqual(edit.removingInlineArtwork().work, "Symphony No. 9")
    }

    /// Every tag the app can edit must arrive, so a field added later cannot be forgotten.
    func testCopyingDescriptiveTagsLeavesNothingBehind() throws {
        let plain = Track(filePath: "/Music/a.flac", title: "A")
        var full = Track(filePath: "/Music/b.flac", title: "B")
        full.artists = ["1"]; full.album = "2"; full.albumArtists = ["3"]; full.genres = ["4"]
        full.trackNumber = 5; full.trackTotal = 6; full.discNumber = 7; full.discTotal = 8
        full.year = 1999; full.originalYear = 1998; full.releaseDate = "1999-01-02"; full.comment = "9"
        full.grouping = "10"; full.copyright = "11"; full.isrc = "12"; full.barcode = "13"
        full.catalogNumber = "14"; full.recordLabel = "15"; full.bpm = 120; full.musicalKey = "Am"
        full.isCompilation = true; full.isGapless.toggle()
        full.sortTitle = "16"; full.sortArtist = "17"; full.sortAlbum = "18"; full.sortAlbumArtist = "19"; full.sortComposer = "20"
        full.composers = ["21"]; full.work = "22"; full.movement = "23"; full.movementNumber = 1; full.movementTotal = 2
        full.conductors = ["24"]; full.performers = ["25"]; full.orchestra = "26"
        full.moods = ["27"]; full.styles = ["28"]; full.customFields = ["X": ["29"]]
        full.musicBrainzTrackID = "30"; full.musicBrainzRecordingID = "31"; full.musicBrainzReleaseID = "32"
        full.musicBrainzArtistID = "33"; full.discogsReleaseID = "34"
        full.lyricsPlain = "35"; full.lyricsSyncedLRC = "[00:01.00]36"; full.artworkHash = "37"; full.hasFrontCover = true
        full.albumType = "live"

        let changeable = Track.diffEditableFields(from: plain, to: full)
        XCTAssertGreaterThan(changeable.count, 40)

        var received = plain
        received.rating = 80
        received.playCount = 12
        received.copyDescriptiveTags(from: full)
        XCTAssertEqual(Track.diffEditableFields(from: full, to: received), [])
        XCTAssertEqual(received.rating, 80)
        XCTAssertEqual(received.playCount, 12)
        XCTAssertEqual(received.filePath, plain.filePath)
    }
}

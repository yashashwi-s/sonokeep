import Darwin
import Foundation
import SonoKeepCore
import XCTest
@testable import SonoKeep

/// End-to-end 50,000-song iPhone simulator verification and regression suite for the six core journeys:
/// Start (Home), Search, Sorting, Scrolling lists, Opening an album, and Changing a playlist.
@MainActor
final class Mobile50kSimulatorTests: XCTestCase {

    // MARK: - Helpers

    private func residentMemoryMB() -> Double {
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

    private func elapsedMs(_ body: () -> Void) -> Double {
        let start = CFAbsoluteTimeGetCurrent()
        body()
        return (CFAbsoluteTimeGetCurrent() - start) * 1000.0
    }

    private func makeStore(_ tracks: [Track]) async throws -> (MobileLibraryStore, LibraryDatabase) {
        let database = try LibraryDatabase.inMemory()
        try await database.upsertTracks(tracks)
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("sim50k-\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        let suite = "sim50k-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }
        let store = MobileLibraryStore(
            database: database,
            artworkCache: MobileArtworkCache(cacheDirectory: folder, database: database),
            userDefaults: defaults
        )
        await store.reload()
        return (store, database)
    }

    private static func makeSyntheticTracks(count: Int, now: Date = Date()) -> [Track] {
        let words = [
            "Ångström", "Angstrom", "Äther", "Ether", "éclair", "Eclair",
            "zebra", "Zebra", "Track 2", "Track 10", "track 1", "The End",
            "End", "10 Years", "9 Years", "Øresund", "Orient", "Night (Live)", "Night"
        ]
        var tracks: [Track] = []
        tracks.reserveCapacity(count)
        for i in 0..<count {
            let albumIdx = i / 12
            let artistIdx = i / 20
            let w = words[(i &* 7) % words.count]
            let artist = "\(words[artistIdx % words.count]) Artist \(artistIdx)"
            let album = "\(words[albumIdx % words.count]) Album \(albumIdx)"
            tracks.append(Track(
                filePath: "/Music/\(artistIdx)/\(albumIdx)/\(i).flac",
                dateAdded: now.addingTimeInterval(-Double(i % 400) * 86_400),
                format: .flac,
                sampleRate: i % 4 == 0 ? 96_000 : 44_100,
                bitDepth: i % 4 == 0 ? 24 : 16,
                durationSeconds: Double(120 + i % 240),
                isLossless: true,
                isHiRes: i % 4 == 0,
                title: "\(w) Song \(i)",
                artists: [artist],
                album: album,
                albumArtists: [artist],
                genres: ["Genre \(i % 15)"],
                trackNumber: (i % 12) + 1,
                discNumber: 1,
                year: 1965 + (albumIdx % 60),
                rating: (i % 6) * 20,
                playCount: i % 5 == 0 ? (i % 25) : 0,
                lastPlayed: i % 5 == 0 ? now.addingTimeInterval(-Double((i % 180) + 1) * 86_400) : nil,
                isLoved: i % 13 == 0,
                resumePositionSeconds: (i % 5_000 == 0) ? 75.0 : nil
            ))
        }
        return tracks
    }

    // MARK: - Correctness & Parity Tests

    func testHomeShelfBoundedSelectionMatchesFullScanAndSort() async throws {
        let now = Date()
        let tracks = Self.makeSyntheticTracks(count: 600, now: now)
        let (store, _) = try await makeStore(tracks)

        // 1. Track shelves: .availableOffline, .hiResAudio, .rediscover, .continueListening
        let offlineItem = HomeSectionItem(kind: .availableOffline, isVisible: true, rule: HomeSectionFilterRule(limit: 16))
        let expectedOffline = Array(store.tracks.filter { !$0.isOffline }.prefix(16)).map(\.id)
        XCTAssertEqual(store.tracks(forSection: offlineItem).map(\.id), expectedOffline)

        let hiResSortedItem = HomeSectionItem(
            kind: .hiResAudio,
            isVisible: true,
            rule: HomeSectionFilterRule(limit: 20, sort: .recentlyAdded, hiResOnly: true)
        )
        let expectedHiRes = Array(
            store.tracks
                .filter { $0.isHiRes || $0.format == .dsf || $0.format == .dff || $0.sampleRate > 48_000 || $0.bitDepth > 16 }
                .sorted { $0.dateAdded > $1.dateAdded }
                .prefix(20)
        ).map(\.id)
        XCTAssertEqual(store.tracks(forSection: hiResSortedItem).map(\.id), expectedHiRes)

        let titleSortedItem = HomeSectionItem(
            kind: .albums,
            isVisible: true,
            rule: HomeSectionFilterRule(limit: 24, sort: .titleAscending)
        )
        let expectedTitleAlbums = Array(
            store.groupedAlbums
                .sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
                .prefix(24)
        ).map(\.id)
        XCTAssertEqual(store.albums(forSection: titleSortedItem).map(\.id), expectedTitleAlbums)

        let yearSortedItem = HomeSectionItem(
            kind: .albums,
            isVisible: true,
            rule: HomeSectionFilterRule(limit: 20, sort: .yearDescending)
        )
        let expectedYearAlbums = Array(
            store.groupedAlbums
                .sorted { ($0.year ?? 0) > ($1.year ?? 0) }
                .prefix(20)
        ).map(\.id)
        XCTAssertEqual(store.albums(forSection: yearSortedItem).map(\.id), expectedYearAlbums)

        // 2. Favorite artists exact ranking parity
        let expectedFavArtists: [String] = store.artists
            .map { artist -> (score: Int, artist: MobileArtistGroup) in
                let score = artist.songs.reduce(0) { $0 + $1.song.playCount + ($1.song.isLoved ? 5 : 0) }
                return (score, artist)
            }
            .sorted { lhs, rhs in
                if lhs.score != rhs.score { return lhs.score > rhs.score }
                if lhs.artist.songs.count != rhs.artist.songs.count { return lhs.artist.songs.count > rhs.artist.songs.count }
                return lhs.artist.name.localizedStandardCompare(rhs.artist.name) == .orderedAscending
            }
            .prefix(12)
            .map(\.artist.id)
        XCTAssertEqual(store.favoriteArtists(limit: 12).map(\.id), expectedFavArtists)

        // 3. Incremental cachedContinueListeningTracks updates via applySurgicalTrackPatches
        let continueItem = HomeSectionItem(kind: .continueListening, isVisible: true)
        let target = try XCTUnwrap(store.tracks.first { $0.resumePositionSeconds == nil })
        XCTAssertFalse(store.tracks(forSection: continueItem).contains { $0.id == target.id })

        store.applySurgicalTrackPatches(trackIDs: [target.id], refreshSmartPlaylists: false) { t in
            t.resumePositionSeconds = 60
            t.lastPlayed = now.addingTimeInterval(60)
        }
        XCTAssertEqual(store.tracks(forSection: continueItem).first?.id, target.id)
        XCTAssertTrue(store.albums(forSection: continueItem).contains { album in
            album.tracks.contains { $0.id == target.id }
        })

        // Clearing resume position removes it immediately
        store.applySurgicalTrackPatches(trackIDs: [target.id], refreshSmartPlaylists: false) { t in
            t.resumePositionSeconds = nil
        }
        XCTAssertFalse(store.tracks(forSection: continueItem).contains { $0.id == target.id })
    }

    func testSmartPlaylistScopingAndManualPlaylistSummaryLiveCover() async throws {
        let tracks = Self.makeSyntheticTracks(count: 800)
        let (store, _) = try await makeStore(tracks)

        let manual = try await store.createManualPlaylist(name: "Favorites", trackIDs: [tracks[0].id, tracks[1].id])
        let initialSummary = store.manualPlaylistSummary(for: manual)
        XCTAssertEqual(initialSummary.localCount, 2)
        XCTAssertEqual(initialSummary.coverTrack?.id, tracks[0].id)

        // Patching artworkHash on the cover track must update coverTrack without wiping count cache
        store.applySurgicalTrackPatches(trackIDs: [tracks[0].id], refreshSmartPlaylists: false) { t in
            t.artworkHash = "fresh-cover-hash"
        }
        let patchedSummary = store.manualPlaylistSummary(for: manual)
        XCTAssertEqual(patchedSummary.localCount, 2)
        XCTAssertEqual(patchedSummary.coverTrack?.artworkHash, "fresh-cover-hash")

        // Non-playlist smart playlist vs playlist-referencing smart playlist
        let losslessSmart = SmartPlaylist(
            name: "All Lossless",
            rootGroup: SmartRuleGroup(
                matchMode: .all,
                children: [.predicate(SmartRulePredicate(field: .isLossless, op: .isTrue, value: "true"))]
            )
        )
        let playlistRefSmart = SmartPlaylist(
            name: "In Favorites",
            rootGroup: SmartRuleGroup(
                matchMode: .all,
                children: [.predicate(SmartRulePredicate(field: .playlist, op: .equals, value: manual.id.uuidString))]
            )
        )
        XCTAssertFalse(MobileLibraryStore.smartPlaylistReferencesPlaylist(losslessSmart.rootGroup))
        XCTAssertTrue(MobileLibraryStore.smartPlaylistReferencesPlaylist(playlistRefSmart.rootGroup))

        try await store.upsertSmartPlaylist(losslessSmart)
        try await store.upsertSmartPlaylist(playlistRefSmart)

        // Wait for background evaluation (>500 tracks)
        let ready = await eventually(within: 10) {
            store.songCount(in: losslessSmart) == 800 && store.songCount(in: playlistRefSmart) == 2
        }
        XCTAssertTrue(ready)

        // sharedSongsAndSeconds must match songsAndSeconds
        let shared = store.sharedSongsAndSeconds(in: losslessSmart)
        let copied = store.songsAndSeconds(in: losslessSmart)
        XCTAssertEqual(shared.songs.count, copied.songs.count)
        XCTAssertEqual(shared.seconds, copied.seconds, accuracy: 0.001)

        // Adding a track to manual playlist must update playlistRefSmart without breaking losslessSmart
        try await store.addTracks([tracks[2].id], toManualPlaylist: manual.id)
        let updatedRef = await eventually(within: 10) {
            store.songCount(in: playlistRefSmart) == 3
        }
        XCTAssertTrue(updatedRef)
        XCTAssertEqual(store.songCount(in: losslessSmart), 800)
    }

    /// Each change stops the search started by the one before. What was stopped has to be searched all the same.
    func testSmartPlaylistsChangedOneAfterTheOtherAllFindTheirSongs() async throws {
        let tracks = Self.makeSyntheticTracks(count: 3_000)
        let (store, _) = try await makeStore(tracks)
        func smart(_ name: String, _ field: SmartRuleField) -> SmartPlaylist {
            SmartPlaylist(name: name, rootGroup: SmartRuleGroup(
                matchMode: .all, children: [.predicate(SmartRulePredicate(field: field, op: .isTrue, value: "true"))]
            ))
        }
        let loved = smart("Loved", .isLoved)
        let lossless = smart("Lossless", .isLossless)
        let lovedBefore = tracks.filter(\.isLoved).count
        try await store.upsertSmartPlaylist(loved)
        try await store.upsertSmartPlaylist(lossless)
        let manual = try await store.createManualPlaylist(name: "Any", trackIDs: [tracks[0].id])
        let bothFound = await eventually(within: 10) {
            store.songCount(in: loved) == lovedBefore && store.songCount(in: lossless) == tracks.count
        }
        XCTAssertTrue(bothFound)

        let song = try XCTUnwrap(tracks.first { !$0.isLoved })
        store.applySurgicalTrackPatches(trackIDs: [song.id], refreshSmartPlaylists: true) { $0.isLoved = true }
        try await store.addTracks([song.id], toManualPlaylist: manual.id)
        let heartCounted = await eventually(within: 10) { store.songCount(in: loved) == lovedBefore + 1 }
        XCTAssertTrue(heartCounted, "The heart was given just before a song went into another playlist")
    }

    func testPlaylistRowsAndArrangePreserveDuplicatesAndUnsortedTail() {
        let tracks = Self.makeSyntheticTracks(count: 25)
        let table = SongTable(tracks)
        let ids = tracks.prefix(20).map(\.id) + [tracks[3].id, tracks[7].id, tracks[3].id]
        let rows = PlaylistRows(of: ids) { table.shared($0) }
        XCTAssertEqual(rows.rows.count, ids.count)
        XCTAssertEqual(rows.songs.count, ids.count)
        XCTAssertEqual(rows.songIDs, ids)
        XCTAssertEqual(rows.slots, Array(0..<ids.count))

        let partialSorted = Array(tracks.prefix(15).map(\.id).reversed())
        let arranged = PlaylistSongOrder.arrange(rows.rows, as: partialSorted, id: \.id.song)
        XCTAssertEqual(arranged.count, rows.rows.count)
        // First 15 unique tracks (plus 3 duplicates of tracks[3] & tracks[7]) come in partialSorted order
        let track3Positions = arranged.enumerated().filter { $0.element.id.song == tracks[3].id }.map(\.offset)
        XCTAssertEqual(track3Positions.count, 3)
        XCTAssertEqual(track3Positions[1], track3Positions[0] + 1)
        XCTAssertEqual(track3Positions[2], track3Positions[0] + 2)
        // Unsorted tail (indices 15..19) remains at the end in original order
        XCTAssertEqual(arranged.suffix(5).map(\.id.song), Array(tracks[15..<20].map(\.id)))
    }

    func testPlayShuffledAndSharedSongsDeliverLiveTracksOffMain() async throws {
        let tracks = Self.makeSyntheticTracks(count: 2_200)
        let (store, _) = try await makeStore(tracks)

        let targetID = tracks[1_500].id
        store.applySurgicalTrackPatches(trackIDs: [targetID], refreshSmartPlaylists: false) { $0.isLoved = true }

        var playedTracks: [Track] = []
        var playedStartIndex: Int = -1
        store.onPlayTracks = { list, idx in
            playedTracks = list
            playedStartIndex = idx
        }

        store.playShuffled(tracks: tracks)
        let shuffledDelivered = await eventually(within: 10) { playedTracks.count == tracks.count }
        XCTAssertTrue(shuffledDelivered)
        XCTAssertEqual(playedStartIndex, 0)
        XCTAssertEqual(playedTracks.first(where: { $0.id == targetID })?.isLoved, true)

        // Now test play(songs:startingAt:shuffled:)
        playedTracks = []
        let sharedSongs = tracks.compactMap { store.sharedSong(by: $0.id) }
        store.play(songs: sharedSongs, startingAt: 42, shuffled: false)
        let sharedDelivered = await eventually(within: 10) { playedTracks.count == sharedSongs.count }
        XCTAssertTrue(sharedDelivered)
        XCTAssertEqual(playedStartIndex, 42)
        XCTAssertEqual(playedTracks[42].id, tracks[42].id)
        XCTAssertEqual(playedTracks.first(where: { $0.id == targetID })?.isLoved, true)
    }

    // MARK: - Full 50,000-Song Six-Journey Simulator Verification

    func testFiftyThousandSongSixJourneysOnSimulator() async throws {
        let rssStart = residentMemoryMB()
        let now = Date()
        let tracks = Self.makeSyntheticTracks(count: 50_000, now: now)
        let (store, _) = try await makeStore(tracks)
        XCTAssertEqual(store.tracks.count, 50_000)

        // --- Journey 1: Start (Home shelves on @MainActor) ---
        let defaultHomeMs = elapsedMs {
            for item in HomeSectionConfig.default.visibleSections {
                switch item.kind {
                case .recentlyAdded, .albums, .unplayedAlbums, .rediscover, .hiResAudio, .availableOffline:
                    _ = store.albums(forSection: item)
                case .continueListening, .recentlyPlayed, .mostPlayed, .loved, .thisTimeLastYear, .genre, .smartPlaylist:
                    _ = store.tracks(forSection: item)
                case .favoriteArtists:
                    _ = store.favoriteArtists(forSection: item)
                case .savedQueues:
                    _ = store.savedQueues(forSection: item)
                case .bookmarks:
                    break
                }
            }
        }
        let offlineShelfMs = elapsedMs {
            let item = HomeSectionItem(kind: .availableOffline, isVisible: true, rule: HomeSectionFilterRule(limit: 16))
            XCTAssertEqual(store.tracks(forSection: item).count, 16)
        }
        let hiResShelfMs = elapsedMs {
            let item = HomeSectionItem(kind: .hiResAudio, isVisible: true, rule: HomeSectionFilterRule(limit: 20, sort: .recentlyAdded, hiResOnly: true))
            XCTAssertEqual(store.tracks(forSection: item).count, 20)
        }
        let titleAlbumsMs = elapsedMs {
            let item = HomeSectionItem(kind: .albums, isVisible: true, rule: HomeSectionFilterRule(limit: 24, sort: .titleAscending))
            XCTAssertEqual(store.albums(forSection: item).count, 24)
        }
        let favArtistsMs = elapsedMs {
            XCTAssertEqual(store.favoriteArtists(limit: 12).count, 12)
        }

        // --- Journey 2: Search ---
        let searchStart = CFAbsoluteTimeGetCurrent()
        let searchHits = await store.search(query: "Ångström", limitPerCategory: 25)
        let searchMs = (CFAbsoluteTimeGetCurrent() - searchStart) * 1000.0
        XCTAssertFalse(searchHits.songs.isEmpty)

        // --- Journey 3: Sorting & Off-Main Shuffle ---
        var shuffleDispatched = false
        store.onPlayTracks = { list, _ in
            if list.count == 50_000 { shuffleDispatched = true }
        }
        let shuffleTapMainActorMs = elapsedMs {
            store.playShuffled(tracks: store.tracks)
        }
        let shuffleFinished = await eventually(within: 15) { shuffleDispatched }
        XCTAssertTrue(shuffleFinished)

        let sortQuery = SongListQuery(filter: .all, sort: .title, ascending: true, version: store.searchIndexVersion)
        let nameOrder = store.songNameOrder
        let sortStart = CFAbsoluteTimeGetCurrent()
        let sortedTracks = await Task.detached(priority: .userInitiated) {
            sortQuery.rows(in: tracks, order: nameOrder)
        }.value
        let sortTitleMs = (CFAbsoluteTimeGetCurrent() - sortStart) * 1000.0
        XCTAssertEqual(sortedTracks.count, 50_000)

        // --- Journey 4: Scrolling Lists (200 visible rows across all 5 lists) ---
        let scroll200RowsMs = elapsedMs {
            for i in 10_000..<10_200 {
                _ = store.track(by: sortedTracks[i].id)
            }
            for i in 0..<min(200, store.groupedAlbums.count) {
                _ = store.groupedAlbums[i].title
            }
            for i in 0..<min(200, store.artists.count) {
                _ = store.artists[i].songs.count
            }
            for folder in store.folders.prefix(200) {
                _ = store.folderSummary(folder, songCount: folder.songs.count)
            }
        }

        // --- Journey 5: Opening an Album & Loving it ---
        let sampleAlbum = try XCTUnwrap(store.groupedAlbums[store.groupedAlbums.count / 2])
        let openAlbumMs = elapsedMs {
            let resolved = store.album(by: sampleAlbum.id)
            XCTAssertEqual(resolved?.id, sampleAlbum.id)
            _ = store.resolvedArtistKey(for: sampleAlbum.albumArtist)
        }
        let loveAlbumMs = elapsedMs {
            store.applySurgicalTrackPatches(trackIDs: sampleAlbum.trackIDs, refreshSmartPlaylists: false) { $0.isLoved = true }
        }

        // --- Journey 6: Changing a Playlist (5k manual + 50k smart) ---
        let pl5kIDs = Array(tracks.prefix(5_000).map(\.id))
        let manual = try await store.createManualPlaylist(name: "Big 5k Playlist", trackIDs: pl5kIDs)
        let manualSummaryMs = elapsedMs {
            let summary = store.manualPlaylistSummary(for: manual)
            XCTAssertEqual(summary.localCount, 5_000)
        }
        let playlistRows5kMs = elapsedMs {
            let pageRows = PlaylistPageRows()
            let content = pageRows.content(of: manual.trackIDs, version: store.songsVersion) { store.sharedSong(by: $0) }
            XCTAssertEqual(content.rows.count, 5_000)
            let arranged = pageRows.rows(as: Array(manual.trackIDs.reversed()))
            XCTAssertEqual(arranged.count, 5_000)
        }

        let bigSmart = SmartPlaylist(
            name: "All 50k Lossless",
            rootGroup: SmartRuleGroup(
                matchMode: .all,
                children: [.predicate(SmartRulePredicate(field: .isLossless, op: .isTrue, value: "true"))]
            )
        )
        try await store.upsertSmartPlaylist(bigSmart)
        // Saving gives it a new date, and the pages ask with the saved one.
        let savedSmart = try XCTUnwrap(store.smartPlaylists.first { $0.id == bigSmart.id })
        // Immediate MainActor read while background evaluation runs must NOT block for 1,000+ ms!
        let smartImmediateReadMs = elapsedMs {
            _ = store.songCount(in: savedSmart)
            _ = store.sharedSongsAndSeconds(in: savedSmart)
        }
        let smartEvaluated = await eventually(within: 60) {
            store.songCount(in: savedSmart) == 50_000
        }
        XCTAssertTrue(smartEvaluated)

        let smartDetail50kMs = elapsedMs {
            let shown = store.sharedSongsAndSeconds(in: savedSmart)
            XCTAssertEqual(shown.songs.count, 50_000)
            XCTAssertGreaterThan(shown.seconds, 0)
        }

        // Adding 1 track to manual playlist when no smart playlist references `.playlist` must stay instant
        let addTrackStart = CFAbsoluteTimeGetCurrent()
        try await store.addTracks([tracks[10_000].id], toManualPlaylist: manual.id)
        let addTrackMs = (CFAbsoluteTimeGetCurrent() - addTrackStart) * 1000.0

        let rssEnd = residentMemoryMB()
        print("""
        [SIM50K] 50,000 songs | RSS: \(String(format: "%.1f -> %.1f", rssStart, rssEnd)) MB
        [SIM50K] J1 Start: defaultHome=\(String(format: "%.2f", defaultHomeMs))ms offline=\(String(format: "%.2f", offlineShelfMs))ms hiRes=\(String(format: "%.2f", hiResShelfMs))ms titleAlbums=\(String(format: "%.2f", titleAlbumsMs))ms favArtists=\(String(format: "%.2f", favArtistsMs))ms
        [SIM50K] J2 Search: query=\(String(format: "%.2f", searchMs))ms
        [SIM50K] J3 Sort: shuffleTapMainActor=\(String(format: "%.2f", shuffleTapMainActorMs))ms sortTitleBg=\(String(format: "%.2f", sortTitleMs))ms
        [SIM50K] J4 Scroll: 200rows=\(String(format: "%.2f", scroll200RowsMs))ms
        [SIM50K] J5 Album: open=\(String(format: "%.2f", openAlbumMs))ms loveAlbum=\(String(format: "%.2f", loveAlbumMs))ms
        [SIM50K] J6 Playlist: summary5k=\(String(format: "%.2f", manualSummaryMs))ms rows+arrange5k=\(String(format: "%.2f", playlistRows5kMs))ms smartImmediate=\(String(format: "%.2f", smartImmediateReadMs))ms smartDetail50k=\(String(format: "%.2f", smartDetail50kMs))ms addTrack=\(String(format: "%.2f", addTrackMs))ms
        """)

        // Guardrails scaled via timeLimit(...) so Debug CI simulator never flakes while catching any O(N) regression
        XCTAssertLessThan(defaultHomeMs, timeLimit(60), "Default Home render should stay fast on @MainActor")
        XCTAssertLessThan(offlineShelfMs, timeLimit(25), "Available Offline shelf must early-exit without copying 50k tracks")
        XCTAssertLessThan(titleAlbumsMs, timeLimit(60), "Albums titleAscending shelf must use albumTitleRanks + top-K")
        XCTAssertLessThan(favArtistsMs, timeLimit(25), "Favorite artists must serve from precomputed cache")
        XCTAssertLessThan(shuffleTapMainActorMs, timeLimit(25), "Shuffle tap must offload 50k shuffle from @MainActor")
        XCTAssertLessThan(scroll200RowsMs, timeLimit(30), "200 visible rows must stay O(1) per row")
        XCTAssertLessThan(openAlbumMs, timeLimit(20), "Opening an album must be O(1) on @MainActor")
        XCTAssertLessThan(smartImmediateReadMs, timeLimit(25), "New smart playlist must not fall back to sync 50k evaluation on @MainActor")
        XCTAssertLessThan(smartDetail50kMs, timeLimit(60), "SmartPlaylistDetailView must not copy 50k Track structs on @MainActor")
    }
}

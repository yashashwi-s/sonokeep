import Foundation
import SonoKeepCore
import XCTest
@testable import SonoKeep

/// Regression tests for the NEON mobile speed optimizations across folder trees, surgical track patches,
/// top-K Home lists, filtered search, scoped tag-edit grouping, and startup path repair.
@MainActor
final class MobileNeonSpeedTests: XCTestCase {

    // MARK: - Helpers

    private func makeStore(_ tracks: [Track], sources: [LibrarySource] = []) async throws -> MobileLibraryStore {
        let database = try LibraryDatabase.inMemory()
        for source in sources {
            try await database.upsertSource(source)
        }
        try await database.upsertTracks(tracks)
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("neon-speed-\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        let suite = "neon-speed-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }
        let store = MobileLibraryStore(
            database: database,
            artworkCache: MobileArtworkCache(cacheDirectory: folder, database: database),
            userDefaults: defaults
        )
        await store.reload()
        return store
    }

    private func eventually(timeout: TimeInterval = 20, _ condition: @MainActor () -> Bool) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(25))
        }
        return condition()
    }

    // MARK: - Commit 1: parentDirectoryPath

    func testParentDirectoryPathMatchesFoundationURLAcrossEdgeCases() {
        let cases = [
            "/",
            "///",
            "/a",
            "/a/",
            "/a/b.flac",
            "/a/b/",
            "/a//b.flac",
            "/drive/Music/Zappa/Live/One.flac",
            "/drive/Music/Artist Name/Album (Disc 1)/01 Track.flac",
            "/a/.hidden.flac",
            "/a/./b.flac",
            "/a/../b.flac",
            "relative/song.flac",
            "song.flac",
            ""
        ]
        for raw in cases {
            var expected = URL(fileURLWithPath: raw).deletingLastPathComponent().path
            while expected.count > 1 && expected.hasSuffix("/") {
                expected.removeLast()
            }
            let actual = MobileLibraryStore.parentDirectoryPath(of: raw)
            XCTAssertEqual(actual, expected, "Mismatch for input \(raw.debugDescription)")
        }
    }

    // MARK: - Commit 1: bounded top-K firstSongs tie-breaking

    func testTopKFirstSongsPreservesExactTieBreakingAndEdgeCases() {
        let sameDate = Date(timeIntervalSince1970: 1_700_000_000)
        var library: [Track] = []
        let titles = ["Track 10", "Track 2", "Track 1", "Ångström", "Angstrom", "zebra", "Alpha", "Track 2"]
        for i in 0..<250 {
            let title = titles[i % titles.count]
            library.append(Track(
                filePath: "/Music/A/\(i).flac",
                dateAdded: Date(timeIntervalSince1970: 1_700_000_000 + Double(i % 5) * 3_600),
                format: .flac,
                durationSeconds: 180,
                isLossless: true,
                title: title,
                artists: ["Artist \(i % 7)"],
                album: "Album \(i % 9)",
                playCount: i % 6,
                lastPlayed: i % 2 == 0 ? sameDate.addingTimeInterval(Double(i % 4) * 60) : nil,
                isLoved: i % 3 == 0,
                lovedUpdatedAt: i % 3 == 0 ? sameDate.addingTimeInterval(Double(i % 3) * 60) : nil
            ))
        }

        func titleOrder(_ a: Track, _ b: Track) -> ComparisonResult {
            a.displayTitle.localizedStandardCompare(b.displayTitle)
        }
        let indexed = Array(library.enumerated())

        let expectedAdded = indexed.sorted { lhs, rhs in
            if lhs.element.dateAdded != rhs.element.dateAdded { return lhs.element.dateAdded > rhs.element.dateAdded }
            let cmp = titleOrder(lhs.element, rhs.element)
            if cmp != .orderedSame { return cmp == .orderedAscending }
            return lhs.offset < rhs.offset
        }.map(\.element.id)

        let expectedMost = indexed.filter { $0.element.playCount > 0 }.sorted { lhs, rhs in
            if lhs.element.playCount != rhs.element.playCount { return lhs.element.playCount > rhs.element.playCount }
            let d1 = lhs.element.lastPlayed ?? .distantPast
            let d2 = rhs.element.lastPlayed ?? .distantPast
            if d1 != d2 { return d1 > d2 }
            let cmp = titleOrder(lhs.element, rhs.element)
            if cmp != .orderedSame { return cmp == .orderedAscending }
            return lhs.offset < rhs.offset
        }.map(\.element.id)

        let expectedLoved = indexed.filter(\.element.isLoved).sorted { lhs, rhs in
            let d1 = lhs.element.lovedUpdatedAt ?? lhs.element.dateAdded
            let d2 = rhs.element.lovedUpdatedAt ?? rhs.element.dateAdded
            if d1 != d2 { return d1 > d2 }
            let cmp = titleOrder(lhs.element, rhs.element)
            if cmp != .orderedSame { return cmp == .orderedAscending }
            return lhs.offset < rhs.offset
        }.map(\.element.id)

        for limit in [1, 7, 32, 128, 500] {
            XCTAssertEqual(
                MobileLibraryStore.computeRecentlyAddedTracks(from: library, limit: limit).map(\.id),
                Array(expectedAdded.prefix(limit)),
                "recentlyAdded mismatch at limit=\(limit)"
            )
            XCTAssertEqual(
                MobileLibraryStore.computeMostPlayedTracks(from: library, limit: limit).map(\.id),
                Array(expectedMost.prefix(limit)),
                "mostPlayed mismatch at limit=\(limit)"
            )
            XCTAssertEqual(
                MobileLibraryStore.computeLovedTracks(from: library, limit: limit).map(\.id),
                Array(expectedLoved.prefix(limit)),
                "loved mismatch at limit=\(limit)"
            )
        }
        XCTAssertTrue(MobileLibraryStore.computeRecentlyAddedTracks(from: [], limit: 10).isEmpty)
    }

    // MARK: - Commit 1: repairRelocatedSongs linked-folder skip vs relocated managed track

    func testRepairRelocatedSongsSkipsLinkedFoldersButRepairsOfflineManagedTrack() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("repair-test-\(UUID().uuidString)", isDirectory: true)
        let managedMusic = root.appendingPathComponent("Music", isDirectory: true)
        try FileManager.default.createDirectory(at: managedMusic, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }

        // Place a file inside managedMusic with the same relative path as both tracks.
        let managedFile = managedMusic.appendingPathComponent("SameSong.flac")
        try Data("audio".utf8).write(to: managedFile)

        let linkedStore = LinkedFoldersStore(storageURL: root.appendingPathComponent("linked.json"))
        let linkedSourceID = UUID()
        linkedStore.upsert(LinkedFolderRecord(
            id: linkedSourceID,
            displayName: "Unplugged NAS",
            rootPath: "/Volumes/NAS/Music",
            bookmarkData: Data([0x01]),
            providerKind: .networkServer
        ))

        let linkedTrack = Track(
            sourceID: linkedSourceID,
            filePath: "/Volumes/NAS/Music/SameSong.flac",
            relativePath: "SameSong.flac",
            isOffline: true,
            title: "Linked Track"
        )
        let relocatedOfflineManaged = Track(
            filePath: "/var/mobile/Containers/Data/Application/OLD-UUID/Library/Application Support/SonoKeepMobile/Music/SameSong.flac",
            relativePath: "SameSong.flac",
            isOffline: true,
            title: "Relocated Managed Track"
        )

        let db = try LibraryDatabase.inMemory()
        try await db.upsertSource(LibrarySource(id: linkedSourceID, name: "Unplugged NAS", rootPath: "/Volumes/NAS/Music"))
        try await db.upsertTracks([linkedTrack, relocatedOfflineManaged])

        let repaired = await MobileTrackPathResolver.repairRelocatedSongs(
            [linkedTrack, relocatedOfflineManaged],
            in: db,
            musicDirectoryURL: managedMusic,
            linkedFolders: linkedStore
        )

        XCTAssertEqual(repaired, 1)
        let updatedLinked = try await db.fetchTrack(id: linkedTrack.id)
        let updatedManaged = try await db.fetchTrack(id: relocatedOfflineManaged.id)
        XCTAssertEqual(updatedLinked?.filePath, linkedTrack.filePath, "Linked-folder track must not be relocated")
        XCTAssertEqual(updatedManaged?.filePath, managedFile.path, "Relocated offline managed track must still be repaired")
    }

    // MARK: - Commit 2: Overlapping folders surgical patch

    func testSurgicalPatchUpdatesBothOverlappingLinkedFolderTreesAndLookupMap() async throws {
        let outer = LibrarySource(name: "Songs", rootPath: "/drive/Songs")
        let inner = LibrarySource(name: "Zappa", rootPath: "/drive/Songs/Zappa")
        let song = Track(
            sourceID: outer.id,
            filePath: "/drive/Songs/Zappa/Live/One.flac",
            title: "One",
            artists: ["Frank Zappa"],
            album: "Live",
            isLoved: false
        )
        let untouched = Track(
            sourceID: inner.id,
            filePath: "/drive/Songs/Zappa/Two.flac",
            title: "Two",
            artists: ["Frank Zappa"],
            album: "Live",
            isLoved: false
        )
        let store = try await makeStore([song, untouched], sources: [outer, inner])

        store.applySurgicalTrackPatches(trackIDs: [song.id]) { $0.isLoved = true; $0.rating = 100 }

        // Both the outer subtree and inner subtree must reflect the patched track.
        let outerRoot = try XCTUnwrap(store.folders.first { $0.path == "/drive/Songs" })
        let outerLive = try XCTUnwrap(outerRoot.subfolders.first { $0.path == "/drive/Songs/Zappa" }?
            .subfolders.first { $0.path == "/drive/Songs/Zappa/Live" })
        let innerRoot = try XCTUnwrap(store.folders.first { $0.path == "/drive/Songs/Zappa" })
        let innerLive = try XCTUnwrap(innerRoot.subfolders.first { $0.path == "/drive/Songs/Zappa/Live" })

        XCTAssertEqual(outerLive.songs.first { $0.id == song.id }?.song.isLoved, true)
        XCTAssertEqual(outerLive.songs.first { $0.id == song.id }?.song.rating, 100)
        XCTAssertEqual(innerLive.songs.first { $0.id == song.id }?.song.isLoved, true)
        XCTAssertEqual(innerLive.songs.first { $0.id == song.id }?.song.rating, 100)

        // Lookup map by path must also return updated leaf and ancestor nodes.
        let byPathLive = try XCTUnwrap(store.folder(byPath: "/drive/Songs/Zappa/Live"))
        XCTAssertEqual(byPathLive.songs.first { $0.id == song.id }?.song.isLoved, true)
        let byPathOuter = try XCTUnwrap(store.folder(byPath: "/drive/Songs"))
        XCTAssertEqual(byPathOuter.allTracksRecursive.first { $0.id == song.id }?.isLoved, true)
    }

    // MARK: - Commit 2: In-place cachedAlbumGridResult patch

    func testSurgicalPatchKeepsAlbumGridCacheAliveWithFreshTrackState() async throws {
        let track = Track(
            filePath: "/Music/Artist/Album/01.flac",
            title: "Song One",
            artists: ["Artist"],
            album: "Album",
            rating: 0,
            isLoved: false
        )
        let store = try await makeStore([track])
        let query = AlbumGridQuery(filter: .all, sort: .artist, version: store.searchIndexVersion, search: "")
        store.cachedAlbumGridResult = MobileLibraryStore.CachedAlbumGridResult(
            query: query,
            albums: store.groupedAlbums,
            anchors: []
        )

        store.applySurgicalTrackPatches(trackIDs: [track.id]) {
            $0.isLoved = true
            $0.rating = 80
            $0.playCount = 5
        }

        let cached = try XCTUnwrap(store.cachedAlbumGridResult, "Surgical patch should keep cachedAlbumGridResult warm")
        XCTAssertEqual(cached.query, query)
        let patchedTrack = try XCTUnwrap(cached.albums.first?.tracks.first { $0.id == track.id })
        XCTAssertTrue(patchedTrack.isLoved)
        XCTAssertEqual(patchedTrack.rating, 80)
        XCTAssertEqual(patchedTrack.playCount, 5)
    }

    // MARK: - Commit 2: Smart playlist & loved cache survive resume-only patch right after heart

    func testResumeOnlyPatchDoesNotCancelInFlightHeartRecomputeAndUpdatesContinueListening() async throws {
        let tracks = (0..<2_600).map { i in
            Track(
                filePath: "/Music/\(i / 50)/\(i).flac",
                format: .flac,
                durationSeconds: 240,
                isLossless: true,
                title: "Song \(i)",
                artists: ["Artist \(i % 40)"],
                album: "Album \(i / 10)",
                isLoved: false
            )
        }
        let store = try await makeStore(tracks)
        let smart = SmartPlaylist(
            name: "Loved Songs",
            rootGroup: SmartRuleGroup(
                matchMode: .all,
                children: [.predicate(SmartRulePredicate(field: .isLoved, op: .isTrue, value: "true"))]
            )
        )
        try await store.upsertSmartPlaylist(smart)

        let targetID = tracks[10].id
        // Prime a non-continue-listening shelf before patching.
        let recentSection = HomeSectionItem(kind: .recentlyAdded, isVisible: true)
        _ = store.albums(forSection: recentSection)

        // Heart followed immediately by a resume-position patch (refreshSmartPlaylists: false).
        store.applySurgicalTrackPatches(trackIDs: [targetID]) { $0.isLoved = true }
        store.applySurgicalTrackPatches(trackIDs: [targetID], refreshSmartPlaylists: false) {
            $0.resumePositionSeconds = 45
        }

        let continueSection = HomeSectionItem(kind: .continueListening, isVisible: true)
        XCTAssertTrue(store.tracks(forSection: continueSection).contains { $0.id == targetID })

        let currentSmart = try XCTUnwrap(store.smartPlaylist(by: smart.id))
        let updatedSmart = await eventually {
            store.tracks(for: currentSmart).contains { $0.id == targetID }
        }
        XCTAssertTrue(updatedSmart, "Resume-only patch must not cancel in-flight heart smart-playlist recompute")
        let updatedLoved = await eventually {
            store.lovedTracks(limit: 16).contains { $0.id == targetID }
        }
        XCTAssertTrue(updatedLoved, "Resume-only patch must not cancel in-flight loved-cache recompute")
    }

    // MARK: - Commit 2: Scoped prepareTagEditGrouping parity

    func testScopedTagEditGroupingMatchesFullLibraryGroupingAcrossScenarios() {
        let t1 = Track(filePath: "/Music/Comp/01.flac", durationSeconds: 200, title: "A", artists: ["Art 1"], album: "Shared Hits", isCompilation: false)
        let t2 = Track(filePath: "/Music/Comp/02.flac", durationSeconds: 210, title: "B", artists: ["A|B"], album: "Shared Hits", isCompilation: false)
        let t3 = Track(filePath: "/Music/Other/01.flac", durationSeconds: 220, title: "C", artists: ["Solo"], album: "Solo LP", trackNumber: 1)
        let t4 = Track(filePath: "/Music/Other/02.flac", durationSeconds: 230, title: "D", artists: ["Solo"], album: "Solo LP", trackNumber: 2)
        let t5 = Track(filePath: "/Music/Other/03.flac", durationSeconds: 240, title: "E", artists: ["Solo"], album: "Solo LP", trackNumber: 3)
        let t6 = Track(filePath: "/Music/Other/04.flac", durationSeconds: 250, title: "F", artists: ["Solo"], album: "Solo LP", trackNumber: 4)
        let all = [t1, t2, t3, t4, t5, t6]

        let grouped = AlbumGrouper.group(tracks: all)
        let albumsByID = Dictionary(uniqueKeysWithValues: grouped.map { ($0.id, $0) })
        var albumsBefore: [UUID: String] = [:]
        for album in grouped {
            for track in album.tracks { albumsBefore[track.id] = album.id }
        }

        func referenceGrouping(draft: MobileTagEditDraft, edited: [Track]) -> ([UUID: AlbumReleaseType], Set<MobileLibraryStore.RenamedAlbum>) {
            var byID = Dictionary(uniqueKeysWithValues: all.map { ($0.id, $0) })
            let editedIDs = Set(edited.map(\.id))
            for orig in edited { byID[orig.id] = draft.applied(to: orig, cover: nil).track }
            let postAlbums = AlbumGrouper.group(tracks: Array(byID.values))
            let postIDs = Set(postAlbums.map(\.id))
            var rel: [UUID: AlbumReleaseType] = [:]
            var ren = Set<MobileLibraryStore.RenamedAlbum>()
            for album in postAlbums {
                for track in album.tracks where editedIDs.contains(track.id) {
                    rel[track.id] = album.releaseType
                    if let old = albumsBefore[track.id], old != album.id, !postIDs.contains(old) {
                        ren.insert(MobileLibraryStore.RenamedAlbum(old: old, new: album.id, title: album.title, artist: album.albumArtist))
                    }
                }
            }
            return (rel, ren)
        }

        // 1. Non-grouping fast path (title + year edit).
        var fastDraft = MobileTagEditDraft()
        fastDraft.title = .set("Renamed Song")
        fastDraft.year = .set(1999)
        XCTAssertFalse(fastDraft.affectsAlbumGroupingOrReleaseType)
        let fastActual = MobileLibraryStore.prepareTagEditGrouping(
            draft: fastDraft, existingTracks: [t3], cover: nil,
            groupedAlbums: grouped, albumsByID: albumsByID, albumsBefore: albumsBefore
        )
        let fastRef = referenceGrouping(draft: fastDraft, edited: [t3])
        XCTAssertEqual(fastActual.releaseTypes, fastRef.0)
        XCTAssertEqual(fastActual.renamedAlbums, fastRef.1)

        // 2. Full album rename -> must detect RenamedAlbum for note migration.
        var renameDraft = MobileTagEditDraft()
        renameDraft.album = .set("Solo LP (Remastered)")
        XCTAssertTrue(renameDraft.affectsAlbumGroupingOrReleaseType)
        let renameActual = MobileLibraryStore.prepareTagEditGrouping(
            draft: renameDraft, existingTracks: [t3, t4, t5, t6], cover: nil,
            groupedAlbums: grouped, albumsByID: albumsByID, albumsBefore: albumsBefore
        )
        let renameRef = referenceGrouping(draft: renameDraft, edited: [t3, t4, t5, t6])
        XCTAssertEqual(renameActual.releaseTypes, renameRef.0)
        XCTAssertEqual(renameActual.renamedAlbums, renameRef.1)
        XCTAssertEqual(renameActual.renamedAlbums.count, 1)

        // 3. Compilation promotion on 1 track in same folder + same album title -> affects sibling too!
        var compDraft = MobileTagEditDraft()
        compDraft.isCompilation = .set(true)
        let compActual = MobileLibraryStore.prepareTagEditGrouping(
            draft: compDraft, existingTracks: [t1], cover: nil,
            groupedAlbums: grouped, albumsByID: albumsByID, albumsBefore: albumsBefore
        )
        let compRef = referenceGrouping(draft: compDraft, edited: [t1])
        XCTAssertEqual(compActual.releaseTypes, compRef.0)
        XCTAssertEqual(compActual.renamedAlbums, compRef.1)
        XCTAssertEqual(compActual.releaseTypes[t1.id], .compilation)
    }

    // MARK: - Commit 2: Hi-Res alignment & filtered search

    func testEffectiveHiResAlignmentAndFilteredArtistSearch() async throws {
        let hiResFlac = Track(
            filePath: "/Music/Miles/Kind/01.flac",
            format: .flac,
            sampleRate: 96_000,
            bitDepth: 24,
            isLossless: true,
            isHiRes: false, // Flag unset, but 24/96 lossless is still effective hi-res
            title: "So What",
            artists: ["Miles Davis"],
            album: "Kind of Blue",
            composers: ["Miles Davis"],
            isLoved: true
        )
        let standardMP3 = Track(
            filePath: "/Music/Other/Album/01.mp3",
            format: .mp3,
            sampleRate: 44_100,
            bitDepth: 16,
            isLossless: false,
            isHiRes: false,
            title: "Standard",
            artists: ["Miles Other"],
            album: "Other",
            composers: ["Other Composer"],
            isLoved: false
        )
        let store = try await makeStore([hiResFlac, standardMP3])
        XCTAssertTrue(store.hasHiResTracks)
        XCTAssertTrue(MobileLibraryStore.isEffectiveHiRes(hiResFlac))
        XCTAssertFalse(MobileLibraryStore.isEffectiveHiRes(standardMP3))

        let lovedHits = await store.search(query: "Miles", limitPerCategory: 10, filter: .loved)
        XCTAssertEqual(lovedHits.artists.map(\.name), ["Miles Davis"])
        XCTAssertEqual(lovedHits.composers.map(\.name), ["Miles Davis"])
    }

    func testSurgicalPatchRefreshesTopNCacheSnapshotsWithoutFullRecompute() async throws {
        let track = Track(
            filePath: "/Music/Artist/Album/01.flac",
            durationSeconds: 200,
            title: "Cached Song",
            artists: ["Artist"],
            album: "Album",
            rating: 20,
            playCount: 5,
            lastPlayed: Date(timeIntervalSince1970: 1_700_000_000),
            isLoved: true
        )
        let store = try await makeStore([track])

        store.applySurgicalTrackPatches(trackIDs: [track.id]) {
            $0.rating = 100
        }

        XCTAssertEqual(store.lovedTracks(limit: 10).first { $0.id == track.id }?.rating, 100)
        XCTAssertEqual(store.mostPlayedTracks(limit: 10).first { $0.id == track.id }?.rating, 100)
        XCTAssertEqual(store.recentlyAddedTracks(limit: 10).first { $0.id == track.id }?.rating, 100)
    }

    func testRecentlyPlayedWithLovedOnlyFilterShowsNewlyLovedSong() async throws {
        let recentlyPlayedLovedOnly = HomeSectionItem(
            kind: .recentlyPlayed,
            isVisible: true,
            rule: HomeSectionFilterRule(lovedOnly: true)
        )
        let mostPlayedLovedOnly = HomeSectionItem(
            kind: .mostPlayed,
            isVisible: true,
            rule: HomeSectionFilterRule(lovedOnly: true)
        )
        let recentlyAddedLovedOnly = HomeSectionItem(
            kind: .recentlyAdded,
            isVisible: true,
            rule: HomeSectionFilterRule(lovedOnly: true)
        )

        // 1. Small library (synchronous recompute path, <= 2_500 tracks)
        let smallPlayedSong = Track(
            filePath: "/Music/Artist/Album/01.flac",
            dateAdded: Date(timeIntervalSince1970: 1_700_000_200),
            durationSeconds: 200,
            title: "Played Song",
            artists: ["Artist"],
            album: "Album",
            playCount: 3,
            lastPlayed: Date(timeIntervalSince1970: 1_700_000_100),
            isLoved: false
        )
        let smallStore = try await makeStore([smallPlayedSong])
        // Prime Home shelf caches before loving the song.
        XCTAssertTrue(smallStore.tracks(forSection: recentlyPlayedLovedOnly).isEmpty)
        XCTAssertTrue(smallStore.tracks(forSection: mostPlayedLovedOnly).isEmpty)
        XCTAssertTrue(smallStore.tracks(forSection: recentlyAddedLovedOnly).isEmpty)

        smallStore.applySurgicalTrackPatches(trackIDs: [smallPlayedSong.id]) {
            $0.isLoved = true
            $0.lovedUpdatedAt = Date(timeIntervalSince1970: 1_700_000_300)
        }

        XCTAssertEqual(smallStore.tracks(forSection: recentlyPlayedLovedOnly).map(\.id), [smallPlayedSong.id])
        XCTAssertEqual(smallStore.tracks(forSection: recentlyPlayedLovedOnly).first?.isLoved, true)
        XCTAssertEqual(smallStore.tracks(forSection: mostPlayedLovedOnly).map(\.id), [smallPlayedSong.id])
        XCTAssertEqual(smallStore.tracks(forSection: recentlyAddedLovedOnly).map(\.id), [smallPlayedSong.id])

        // 2. Large library (> 2_500 tracks: exercises both synchronous in-place patch AND async backgroundPatchRecomputeTask)
        let baseDate = Date(timeIntervalSince1970: 1_700_000_000)
        var largeTracks = (0..<2_600).map { i in
            Track(
                filePath: "/Music/\(i / 50)/\(i).flac",
                dateAdded: baseDate.addingTimeInterval(Double(i)),
                format: .flac,
                durationSeconds: 210,
                isLossless: true,
                title: "Song \(i)",
                artists: ["Artist \(i % 40)"],
                album: "Album \(i / 10)",
                playCount: i == 2_599 ? 4 : 0,
                lastPlayed: i == 2_599 ? baseDate.addingTimeInterval(10_000) : nil,
                isLoved: false
            )
        }
        let targetID = largeTracks[2_599].id
        let largeStore = try await makeStore(largeTracks)
        largeTracks.removeAll()

        // Prime Home shelf caches while target is played but unloved.
        XCTAssertTrue(largeStore.tracks(forSection: recentlyPlayedLovedOnly).isEmpty)
        XCTAssertTrue(largeStore.tracks(forSection: mostPlayedLovedOnly).isEmpty)
        XCTAssertTrue(largeStore.tracks(forSection: recentlyAddedLovedOnly).isEmpty)

        largeStore.applySurgicalTrackPatches(trackIDs: [targetID]) {
            $0.isLoved = true
            $0.lovedUpdatedAt = baseDate.addingTimeInterval(20_000)
        }

        // Synchronously — before backgroundPatchRecomputeTask completes — Recently Played (Loved Only) must show the song.
        XCTAssertEqual(largeStore.tracks(forSection: recentlyPlayedLovedOnly).map(\.id), [targetID])
        XCTAssertEqual(largeStore.tracks(forSection: recentlyPlayedLovedOnly).first?.isLoved, true)
        XCTAssertEqual(largeStore.tracks(forSection: mostPlayedLovedOnly).map(\.id), [targetID])
        XCTAssertEqual(largeStore.tracks(forSection: recentlyAddedLovedOnly).map(\.id), [targetID])

        // Wait for backgroundPatchRecomputeTask to finish updating cachedLovedTracks.
        let lovedRecomputed = await eventually {
            largeStore.lovedTracks(limit: 16).contains { $0.id == targetID }
        }
        XCTAssertTrue(lovedRecomputed, "backgroundPatchRecomputeTask should populate cachedLovedTracks")

        // After backgroundPatchRecomputeTask completes, Recently Played (Loved Only) must still show the song.
        XCTAssertEqual(largeStore.tracks(forSection: recentlyPlayedLovedOnly).map(\.id), [targetID])
        XCTAssertEqual(largeStore.tracks(forSection: recentlyPlayedLovedOnly).first?.isLoved, true)
        XCTAssertEqual(largeStore.tracks(forSection: mostPlayedLovedOnly).map(\.id), [targetID])
        XCTAssertEqual(largeStore.tracks(forSection: recentlyAddedLovedOnly).map(\.id), [targetID])

        // Unloving must immediately remove it from Recently Played (Loved Only) both synchronously and after recompute.
        largeStore.applySurgicalTrackPatches(trackIDs: [targetID]) {
            $0.isLoved = false
            $0.lovedUpdatedAt = baseDate.addingTimeInterval(30_000)
        }
        XCTAssertTrue(largeStore.tracks(forSection: recentlyPlayedLovedOnly).isEmpty)
        let unlovedRecomputed = await eventually {
            !largeStore.lovedTracks(limit: 16).contains { $0.id == targetID }
        }
        XCTAssertTrue(unlovedRecomputed, "backgroundPatchRecomputeTask should drop unloved track from cachedLovedTracks")
        XCTAssertTrue(largeStore.tracks(forSection: recentlyPlayedLovedOnly).isEmpty)
    }

    // MARK: - NIO-4 addendum: Concurrent resumePositionSeconds & ReplayGain during in-flight reload()

    func testPauseResumePositionWithoutLastPlayedChangeSurvivesInFlightReload() async throws {
        let baseDate = Date(timeIntervalSince1970: 1_700_000_000)
        let target = Track(
            filePath: "/Music/LiveSet/01.flac",
            format: .flac,
            durationSeconds: 3_600,
            isLossless: true,
            title: "Live Symphony",
            artists: ["Orchestra"],
            album: "Concert Hall",
            playCount: 1,
            lastPlayed: baseDate,
            resumePositionSeconds: nil
        )
        let store = try await makeStore([target])
        XCTAssertNil(store.track(by: target.id)?.resumePositionSeconds)

        // SQLite snapshot still holds resumePositionSeconds == nil; inject pause delta
        // (resumePosition: 1800, without advancing lastPlayed) deterministically before commit.
        var hookRan = false
        store.onReloadBeforeCommitForTesting = {
            hookRan = true
            XCTAssertTrue(store.isLoading, "onReloadBeforeCommitForTesting must run while reload() is in flight")
            store.applyTrackMetadataDeltaNotification(Notification(
                name: .sonoKeepMobileTrackMetadataDidChange,
                object: nil,
                userInfo: [
                    MobileTrackDeltaUserInfoKey.trackID: target.id,
                    MobileTrackDeltaUserInfoKey.resumePosition: 1_800.0
                ]
            ))
            XCTAssertEqual(store.track(by: target.id)?.resumePositionSeconds, 1_800)
        }
        defer { store.onReloadBeforeCommitForTesting = nil }

        await store.reload()

        XCTAssertTrue(hookRan)
        XCTAssertEqual(store.track(by: target.id)?.resumePositionSeconds, 1_800)
        XCTAssertEqual(store.track(by: target.id)?.lastPlayed, baseDate)
        let continueSection = HomeSectionItem(kind: .continueListening, isVisible: true)
        XCTAssertTrue(store.tracks(forSection: continueSection).contains { $0.id == target.id })
    }

    func testNaturalFinishClearingResumePositionSurvivesInFlightReload() async throws {
        let baseDate = Date(timeIntervalSince1970: 1_700_000_000)
        let target = Track(
            filePath: "/Music/LiveSet/02.flac",
            format: .flac,
            durationSeconds: 3_600,
            isLossless: true,
            title: "Long Track",
            artists: ["Artist"],
            album: "Extended Mix",
            playCount: 1,
            lastPlayed: baseDate,
            resumePositionSeconds: 1_800
        )
        let store = try await makeStore([target])
        XCTAssertEqual(store.track(by: target.id)?.resumePositionSeconds, 1_800)

        // SQLite snapshot still holds stale resumePositionSeconds == 1800; inject natural-finish delta
        // (resumePosition: 0 -> clears to nil, without advancing lastPlayed) deterministically before commit.
        var hookRan = false
        store.onReloadBeforeCommitForTesting = {
            hookRan = true
            XCTAssertTrue(store.isLoading, "onReloadBeforeCommitForTesting must run while reload() is in flight")
            store.applyTrackMetadataDeltaNotification(Notification(
                name: .sonoKeepMobileTrackMetadataDidChange,
                object: nil,
                userInfo: [
                    MobileTrackDeltaUserInfoKey.trackID: target.id,
                    MobileTrackDeltaUserInfoKey.resumePosition: 0.0
                ]
            ))
            XCTAssertNil(store.track(by: target.id)?.resumePositionSeconds)
        }
        defer { store.onReloadBeforeCommitForTesting = nil }

        await store.reload()

        XCTAssertTrue(hookRan)
        XCTAssertNil(store.track(by: target.id)?.resumePositionSeconds)
        XCTAssertEqual(store.track(by: target.id)?.lastPlayed, baseDate)
        let continueSection = HomeSectionItem(kind: .continueListening, isVisible: true)
        XCTAssertFalse(store.tracks(forSection: continueSection).contains { $0.id == target.id })
    }

    func testRatingOnlyPatchDuringInFlightReloadPreservesNewerSQLiteResumePosition() async throws {
        let baseDate = Date(timeIntervalSince1970: 1_700_000_000)
        let target = Track(
            filePath: "/Music/LiveSet/03.flac",
            format: .flac,
            durationSeconds: 3_600,
            isLossless: true,
            title: "Rated Track",
            artists: ["Artist"],
            album: "Album",
            rating: 0,
            playCount: 1,
            lastPlayed: baseDate,
            resumePositionSeconds: nil
        )
        let store = try await makeStore([target])
        XCTAssertNil(store.track(by: target.id)?.resumePositionSeconds)

        // Persist a newer resume position directly in SQLite before reload() reads it,
        // while in-memory store still has resumePositionSeconds == nil.
        try await store.database.updateResumePosition(trackID: target.id, seconds: 720)

        var hookRan = false
        store.onReloadBeforeCommitForTesting = {
            hookRan = true
            XCTAssertTrue(store.isLoading, "onReloadBeforeCommitForTesting must run while reload() is in flight")
            store.applyTrackMetadataDeltaNotification(Notification(
                name: .sonoKeepMobileTrackMetadataDidChange,
                object: nil,
                userInfo: [
                    MobileTrackDeltaUserInfoKey.trackID: target.id,
                    MobileTrackDeltaUserInfoKey.rating: 100
                ]
            ))
            XCTAssertEqual(store.track(by: target.id)?.rating, 100)
            XCTAssertNil(store.track(by: target.id)?.resumePositionSeconds)
        }
        defer { store.onReloadBeforeCommitForTesting = nil }

        await store.reload()

        XCTAssertTrue(hookRan)
        XCTAssertEqual(store.track(by: target.id)?.rating, 100)
        XCTAssertEqual(store.track(by: target.id)?.resumePositionSeconds, 720)
        let continueSection = HomeSectionItem(kind: .continueListening, isVisible: true)
        XCTAssertTrue(store.tracks(forSection: continueSection).contains { $0.id == target.id })
    }

    func testReplayGainDeltaWithoutLastPlayedChangeSurvivesInFlightReload() async throws {
        let baseDate = Date(timeIntervalSince1970: 1_700_000_000)
        let fullTarget = Track(
            filePath: "/Music/LiveSet/04.flac",
            format: .flac,
            durationSeconds: 240,
            isLossless: true,
            title: "Measured Track",
            artists: ["Artist"],
            album: "Album",
            playCount: 1,
            lastPlayed: baseDate
        )
        let partialTarget = Track(
            filePath: "/Music/LiveSet/05.flac",
            format: .flac,
            durationSeconds: 240,
            isLossless: true,
            title: "Partial RG Track",
            artists: ["Artist"],
            album: "Album",
            playCount: 1,
            lastPlayed: baseDate
        )
        let store = try await makeStore([fullTarget, partialTarget])
        XCTAssertNil(store.track(by: fullTarget.id)?.replayGainTrackDb)
        XCTAssertNil(store.track(by: fullTarget.id)?.replayGainTrackPeak)

        // Write a newer SQLite peak on partialTarget so a db-only delta must preserve it.
        var dbPartial = partialTarget
        dbPartial.replayGainTrackPeak = 0.88
        try await store.database.upsertTrack(dbPartial)

        var hookRan = false
        store.onReloadBeforeCommitForTesting = {
            hookRan = true
            XCTAssertTrue(store.isLoading, "onReloadBeforeCommitForTesting must run while reload() is in flight")
            store.applyTrackMetadataDeltaNotification(Notification(
                name: .sonoKeepMobileTrackMetadataDidChange,
                object: nil,
                userInfo: [
                    MobileTrackDeltaUserInfoKey.trackID: fullTarget.id,
                    MobileTrackDeltaUserInfoKey.replayGainTrackDb: -7.5,
                    MobileTrackDeltaUserInfoKey.replayGainTrackPeak: 0.94
                ]
            ))
            store.applyTrackMetadataDeltaNotification(Notification(
                name: .sonoKeepMobileTrackMetadataDidChange,
                object: nil,
                userInfo: [
                    MobileTrackDeltaUserInfoKey.trackID: partialTarget.id,
                    MobileTrackDeltaUserInfoKey.replayGainTrackDb: -6.0
                ]
            ))
        }
        defer { store.onReloadBeforeCommitForTesting = nil }

        await store.reload()

        XCTAssertTrue(hookRan)
        XCTAssertEqual(store.track(by: fullTarget.id)?.replayGainTrackDb, -7.5)
        XCTAssertEqual(store.track(by: fullTarget.id)?.replayGainTrackPeak, 0.94)
        XCTAssertEqual(store.track(by: partialTarget.id)?.replayGainTrackDb, -6.0)
        XCTAssertEqual(store.track(by: partialTarget.id)?.replayGainTrackPeak, 0.88)
    }

    func testDirectSurgicalPatchResumePositionSurvivesInFlightReload() async throws {
        let baseDate = Date(timeIntervalSince1970: 1_700_000_000)
        let target = Track(
            filePath: "/Music/LiveSet/06.flac",
            format: .flac,
            durationSeconds: 3_600,
            isLossless: true,
            title: "Direct Patch Track",
            artists: ["Artist"],
            album: "Album",
            playCount: 1,
            lastPlayed: baseDate,
            resumePositionSeconds: nil
        )
        let store = try await makeStore([target])
        XCTAssertNil(store.track(by: target.id)?.resumePositionSeconds)

        var hookRan = false
        store.onReloadBeforeCommitForTesting = {
            hookRan = true
            XCTAssertTrue(store.isLoading, "onReloadBeforeCommitForTesting must run while reload() is in flight")
            store.applySurgicalTrackPatches(trackIDs: [target.id], refreshSmartPlaylists: false) {
                $0.resumePositionSeconds = 1_234
            }
            XCTAssertEqual(store.track(by: target.id)?.resumePositionSeconds, 1_234)
        }
        defer { store.onReloadBeforeCommitForTesting = nil }

        await store.reload()

        XCTAssertTrue(hookRan)
        XCTAssertEqual(store.track(by: target.id)?.resumePositionSeconds, 1_234)
        XCTAssertEqual(store.track(by: target.id)?.lastPlayed, baseDate)
        let continueSection = HomeSectionItem(kind: .continueListening, isVisible: true)
        XCTAssertTrue(store.tracks(forSection: continueSection).contains { $0.id == target.id })
    }

    // MARK: - NIO-9: Reload Group Builders & TextOrder Ranks

    func testTextOrderRanksMatchesLocalizedStandardCompareOnNumericCaseAndUnicode() {
        let samples = [
            "Track 10",
            "Track 2",
            "Track 1",
            "apple",
            "Apple",
            "Caf\u{00E9}",
            "Cafe\u{0301}",
            "Bj\u{00F6}rk",
            "Bjo\u{0308}rk",
            "Zeta",
            "Track 2",
            ""
        ]
        let ranks = TextOrder.ranks(of: samples)
        XCTAssertEqual(ranks.count, samples.count)
        for i in samples.indices {
            for j in samples.indices {
                let cmp = samples[i].localizedStandardCompare(samples[j])
                switch cmp {
                case .orderedAscending:
                    XCTAssertLessThan(ranks[i], ranks[j], "Expected '\(samples[i])' < '\(samples[j])'")
                case .orderedDescending:
                    XCTAssertGreaterThan(ranks[i], ranks[j], "Expected '\(samples[i])' > '\(samples[j])'")
                case .orderedSame:
                    XCTAssertEqual(ranks[i], ranks[j], "Expected '\(samples[i])' == '\(samples[j])'")
                }
            }
        }
        XCTAssertEqual(TextOrder.ranks(of: []), [])
        XCTAssertEqual(TextOrder.ranks(of: ["Solo"]), [0])
    }

    func testSplitArtistTokensFastPathAndDelimiters() {
        XCTAssertEqual(MobileLibraryStore.splitArtistTokens("Pink Floyd"), ["Pink Floyd"])
        XCTAssertEqual(MobileLibraryStore.splitArtistTokens("Foo Fighters"), ["Foo Fighters"])
        XCTAssertEqual(MobileLibraryStore.splitArtistTokens("Bj\u{00F6}rk"), ["Bj\u{00F6}rk"])
        XCTAssertEqual(MobileLibraryStore.splitArtistTokens("Bjo\u{0308}rk"), ["Bj\u{00F6}rk"])
        XCTAssertEqual(MobileLibraryStore.splitArtistTokens("A/B"), ["A/B"])
        XCTAssertEqual(MobileLibraryStore.splitArtistTokens("A / B"), ["A", "B"])
        XCTAssertEqual(MobileLibraryStore.splitArtistTokens("A; B; C"), ["A", "B", "C"])
        XCTAssertEqual(MobileLibraryStore.splitArtistTokens("Alpha FEAT. Beta"), ["Alpha", "Beta"])
        XCTAssertEqual(MobileLibraryStore.splitArtistTokens("Alpha ft. Beta featuring Gamma / Delta; Epsilon"),
                       ["Alpha", "Beta", "Gamma", "Delta", "Epsilon"])
        XCTAssertEqual(MobileLibraryStore.splitArtistTokens("   "), [])
        XCTAssertEqual(MobileLibraryStore.splitArtistTokens(" ; "), [";"])
    }

    func testBuildArtistGroupsParityAcrossDefaultAndMultiValueSplitModes() {
        let tracks: [Track] = [
            Track(
                filePath: "/Music/Alpha/Album 10/01.flac",
                format: .flac,
                durationSeconds: 180,
                isLossless: true,
                artworkHash: "art-10",
                title: "Song 10",
                artists: ["Alpha feat. Beta"],
                album: "Album 10",
                albumArtists: ["Alpha"],
                trackNumber: 1,
                discNumber: 1,
                year: 2020
            ),
            Track(
                filePath: "/Music/Alpha/Album 2/01.flac",
                format: .flac,
                durationSeconds: 180,
                isLossless: true,
                artworkHash: "art-2",
                title: "Song 2",
                artists: ["Alpha / beta / ALPHA"],
                album: "Album 2",
                albumArtists: ["Alpha"],
                trackNumber: 1,
                discNumber: 1,
                year: 2020
            ),
            Track(
                filePath: "/Music/Bjork/NFD/01.flac",
                format: .flac,
                durationSeconds: 200,
                isLossless: true,
                artworkHash: nil,
                title: "NFC Song",
                artists: ["Bjo\u{0308}rk featuring Sigur Ro\u{0301}s"],
                album: "Homogenic",
                albumArtists: ["Bjo\u{0308}rk"],
                trackNumber: 1,
                discNumber: 1,
                year: 1997
            ),
            Track(
                filePath: "/Music/Bjork/NFC/02.flac",
                format: .flac,
                durationSeconds: 200,
                isLossless: true,
                artworkHash: "bjork-art",
                title: "NFD Song",
                artists: ["Bj\u{00F6}rk ft. Bj\u{00F6}rk"],
                album: "Homogenic",
                albumArtists: ["Bj\u{00F6}rk"],
                trackNumber: 2,
                discNumber: 1,
                year: 1997
            ),
            Track(
                filePath: "/Music/Artist 10/01.flac",
                format: .flac,
                durationSeconds: 150,
                isLossless: true,
                title: "Ten",
                artists: ["Artist 10"],
                album: "Ten Album",
                albumArtists: ["Artist 10"],
                trackNumber: 1,
                discNumber: 1,
                year: 2010
            ),
            Track(
                filePath: "/Music/Artist 2/01.flac",
                format: .flac,
                durationSeconds: 150,
                isLossless: true,
                title: "Two",
                artists: ["Artist 2"],
                album: "Two Album",
                albumArtists: ["Artist 2"],
                trackNumber: 1,
                discNumber: 1,
                year: 2010
            )
        ]

        let albums = AlbumGrouper.group(tracks: tracks)
        var albumsByID: [String: GroupedAlbum] = [:]
        var albumIDs: [UUID: String] = [:]
        for album in albums {
            albumsByID[album.id] = album
            for track in album.tracks { albumIDs[track.id] = album.id }
        }
        let shared = SongTable(tracks)
        let titleRanks = MobileLibraryStore.buildAlbumTitleRanks(for: albums)

        // Default mode: numeric artist ordering ("Artist 2" < "Artist 10") and numeric album tie-break ("Album 2" < "Album 10")
        let defaultGroups = MobileLibraryStore.buildArtistGroups(
            albums: albums,
            tracks: tracks,
            albumsByID: albumsByID,
            albumIDs: albumIDs,
            shared: shared,
            groupByTrackArtist: false,
            splitMultiValue: false,
            albumTitleRanks: titleRanks
        )
        let defaultNoRanks = MobileLibraryStore.buildArtistGroups(
            albums: albums,
            tracks: tracks,
            albumsByID: albumsByID,
            albumIDs: albumIDs,
            shared: shared,
            groupByTrackArtist: false,
            splitMultiValue: false,
            albumTitleRanks: nil
        )
        XCTAssertEqual(defaultGroups.map(\.id), defaultNoRanks.map(\.id))
        XCTAssertEqual(defaultGroups.map(\.name), ["Alpha", "Artist 2", "Artist 10", "Bj\u{00F6}rk"])
        let alphaDefault = defaultGroups.first { $0.id == "alpha" }
        XCTAssertEqual(alphaDefault?.albums.map(\.title), ["Album 2", "Album 10"])
        XCTAssertEqual(alphaDefault?.artworkHash, "art-2")

        // Split multi-value track-artist mode: deduplicates repeated artist per track ("Alpha / beta / ALPHA", "Björk ft. Björk")
        let splitGroups = MobileLibraryStore.buildArtistGroups(
            albums: albums,
            tracks: tracks,
            albumsByID: albumsByID,
            albumIDs: albumIDs,
            shared: shared,
            groupByTrackArtist: true,
            splitMultiValue: true,
            albumTitleRanks: titleRanks
        )
        let splitNoRanks = MobileLibraryStore.buildArtistGroups(
            albums: albums,
            tracks: tracks,
            albumsByID: albumsByID,
            albumIDs: albumIDs,
            shared: shared,
            groupByTrackArtist: true,
            splitMultiValue: true,
            albumTitleRanks: nil
        )
        XCTAssertEqual(splitGroups.map(\.id), splitNoRanks.map(\.id))
        XCTAssertEqual(splitGroups.map(\.name), ["Alpha", "Artist 2", "Artist 10", "Beta", "Bj\u{00F6}rk", "Sigur R\u{00F3}s"])
        XCTAssertEqual(splitGroups.first { $0.id == "alpha" }?.songs.count, 2)
        XCTAssertEqual(splitGroups.first { $0.id == "alpha" }?.albums.map(\.title), ["Album 2", "Album 10"])
        XCTAssertEqual(splitGroups.first { $0.id == "beta" }?.songs.count, 2)
        XCTAssertEqual(splitGroups.first { $0.id == "bj\u{00F6}rk" }?.songs.count, 2)
        XCTAssertEqual(splitGroups.first { $0.id == "bj\u{00F6}rk" }?.artworkHash, "bjork-art")
    }

    func testBuildCategoryGroupsOrderingOneRowPerSongAndSharedRanks() {
        let tracks: [Track] = [
            Track(
                filePath: "/Music/G/10.flac",
                format: .flac,
                durationSeconds: 180,
                isLossless: true,
                artworkHash: "art-10",
                title: "T10",
                artists: ["A"],
                album: "Album 10",
                albumArtists: ["A"],
                genres: ["Rock", "Rock", "   "],
                trackNumber: 1,
                discNumber: 1,
                year: 2021
            ),
            Track(
                filePath: "/Music/G/2.flac",
                format: .flac,
                durationSeconds: 180,
                isLossless: true,
                artworkHash: "art-2",
                title: "T2",
                artists: ["A"],
                album: "Album 2",
                albumArtists: ["A"],
                genres: ["rock", "Genre 10"],
                trackNumber: 1,
                discNumber: 1,
                year: 2021
            ),
            Track(
                filePath: "/Music/G/1.flac",
                format: .flac,
                durationSeconds: 180,
                isLossless: true,
                artworkHash: "art-1",
                title: "T1",
                artists: ["A"],
                album: "Album 1",
                albumArtists: ["A"],
                genres: ["Genre 2"],
                trackNumber: 1,
                discNumber: 1,
                year: 2021
            )
        ]

        let albums = AlbumGrouper.group(tracks: tracks)
        var albumsByID: [String: GroupedAlbum] = [:]
        var albumIDs: [UUID: String] = [:]
        for album in albums {
            albumsByID[album.id] = album
            for track in album.tracks { albumIDs[track.id] = album.id }
        }
        let shared = SongTable(tracks)
        let titleRanks = MobileLibraryStore.buildAlbumTitleRanks(for: albums)

        let withSharedRanks = MobileLibraryStore.buildCategoryGroups(
            tracks: tracks,
            albumsByID: albumsByID,
            albumIDs: albumIDs,
            shared: shared,
            albumTitleRanks: titleRanks
        ) { $0.genres }
        let standalone = MobileLibraryStore.buildCategoryGroups(
            tracks: tracks,
            albumsByID: albumsByID,
            albumIDs: albumIDs,
            shared: shared,
            albumTitleRanks: nil
        ) { $0.genres }

        XCTAssertEqual(withSharedRanks.map(\.id), standalone.map(\.id))
        XCTAssertEqual(withSharedRanks.map(\.name), ["Genre 2", "Genre 10", "Rock"])
        let rock = withSharedRanks.first { $0.id == "rock" }
        XCTAssertEqual(rock?.albums.map(\.title), ["Album 2", "Album 10"])
        XCTAssertEqual(rock?.albums.map(\.id), standalone.first { $0.id == "rock" }?.albums.map(\.id))
        // The first song names the genre twice and is listed once.
        XCTAssertEqual(rock?.songs.map(\.id), [tracks[0].id, tracks[1].id])
        XCTAssertEqual(rock?.artworkHash, "art-2")
    }

    func testBuildFolderTreeNumericFolderOrderingMultiDiscAndLargeUntaggedTieRuns() {
        let linkedRoot = LibrarySource(name: "DAC Drive", rootPath: "/Volumes/DAC")
        let nestedRoot = LibrarySource(name: "HiRes", rootPath: "/Volumes/DAC/HiRes")

        var tracks: [Track] = [
            // Overlapping linked source track (appears under both DAC Drive and HiRes)
            Track(
                sourceID: nestedRoot.id,
                filePath: "/Volumes/DAC/HiRes/Disc 2/01.flac",
                format: .flac,
                durationSeconds: 180,
                isLossless: true,
                title: "Nested Track",
                artists: ["A"],
                album: "HiRes",
                trackNumber: 1,
                discNumber: 2
            ),
            // Numeric folder ordering: Folder 2 before Folder 10
            Track(
                filePath: "/MusicRoot/Folder 10/01.flac",
                format: .flac,
                durationSeconds: 180,
                isLossless: true,
                title: "In Folder 10",
                artists: ["A"],
                album: "F10",
                trackNumber: 1,
                discNumber: 1
            ),
            Track(
                filePath: "/MusicRoot/Folder 2/02.flac",
                format: .flac,
                durationSeconds: 180,
                isLossless: true,
                title: "Disc 2 Track 1",
                artists: ["A"],
                album: "F2",
                trackNumber: 1,
                discNumber: 2
            ),
            Track(
                filePath: "/MusicRoot/Folder 2/01.flac",
                format: .flac,
                durationSeconds: 180,
                isLossless: true,
                title: "Disc 1 Track 2",
                artists: ["A"],
                album: "F2",
                trackNumber: 2,
                discNumber: 1
            )
        ]

        // 12 untagged tracks in one folder (> 8 threshold -> exercises TextOrder.ranks tied-run sorting)
        let looseTitles = [
            "Track 10", "Track 2", "Track 1", "Track 11", "Track 3", "Track 12",
            "apple", "Apple", "Track 4", "Track 5", "Track 6", "Track 2"
        ]
        for (idx, title) in looseTitles.enumerated() {
            tracks.append(Track(
                filePath: "/MusicRoot/Loose/\(String(format: "%02d", idx)).flac",
                format: .flac,
                durationSeconds: 120,
                isLossless: true,
                title: title,
                artists: ["A"],
                album: "Loose",
                trackNumber: nil,
                discNumber: 1
            ))
        }

        let tree = MobileLibraryStore.buildFolderTree(
            tracks: tracks,
            sources: [linkedRoot, nestedRoot],
            musicRootPath: "/MusicRoot"
        )

        // Linked sources first (sorted by name), then On This Device
        XCTAssertEqual(tree.map(\.name), ["DAC Drive", "HiRes", String(localized: "On This Device")])
        XCTAssertEqual(tree[0].totalTrackCount, 1)
        XCTAssertEqual(tree[1].totalTrackCount, 1)

        let onDevice = tree[2]
        XCTAssertEqual(onDevice.subfolders.map(\.name), ["Folder 2", "Folder 10", "Loose"])

        // Multi-disc ordering inside Folder 2
        let folder2 = onDevice.subfolders[0]
        XCTAssertEqual(folder2.tracks.map(\.displayTitle), ["Disc 1 Track 2", "Disc 2 Track 1"])

        // Large untagged tied run (> 8 songs) matches localizedStandardCompare exactly
        let loose = onDevice.subfolders[2]
        let expectedLoose = looseTitles.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        XCTAssertEqual(loose.tracks.map(\.displayTitle), expectedLoose)
    }

    // MARK: - Work-Counting Main-Actor Regression Tests (Machine-Independent)

    func testPlaylistPageRowsSurgicalPatchDoesConstantLookupsInsteadOfRebuildingAllRows() async throws {
        let tracks = (0..<2_500).map { i in
            Track(
                filePath: "/Music/\(i / 50)/\(i).flac",
                format: .flac,
                durationSeconds: Double(120 + (i % 180)),
                isLossless: true,
                title: "Song \(i)",
                artists: ["Artist \(i % 25)"],
                album: "Album \(i / 10)",
                rating: 0,
                isLoved: false
            )
        }
        let store = try await makeStore(tracks)
        // 2,000 tracks plus a duplicate of tracks[5] and one missing ID
        let playlistIDs = tracks.prefix(2_000).map(\.id) + [tracks[5].id, UUID()]
        let page = PlaylistPageRows()
        let sortedOrder = Array(tracks.prefix(2_000).map(\.id).reversed())

        var lookups = 0
        func fetch() -> PlaylistRows {
            lookups = 0
            return page.content(
                of: playlistIDs,
                version: store.songsVersion,
                changedIDs: { store.patchedTrackIDs(since: $0) }
            ) { id in
                lookups += 1
                return store.sharedSong(by: id)
            }
        }

        // Initial build inspects every slot once.
        let initial = fetch()
        XCTAssertEqual(lookups, playlistIDs.count)
        XCTAssertEqual(initial.rows.count, 2_001)
        _ = page.rows(as: sortedOrder)

        // Unchanged redraw performs zero lookups.
        _ = fetch()
        XCTAssertEqual(lookups, 0)

        // Surgical patch of a track NOT in the playlist performs zero lookups.
        store.applySurgicalTrackPatches(trackIDs: [tracks[2_400].id], refreshSmartPlaylists: false) {
            $0.resumePositionSeconds = 45
        }
        _ = fetch()
        XCTAssertEqual(lookups, 0, "Unrelated track patch must not rebuild a large playlist")

        // Surgical patch of a track IN the playlist (appearing twice) performs exactly 1 lookup and matches fresh build.
        store.applySurgicalTrackPatches(trackIDs: [tracks[5].id], refreshSmartPlaylists: false) {
            $0.rating = 100
            $0.isLoved = true
            $0.durationSeconds = 500
        }
        let patched = fetch()
        XCTAssertEqual(lookups, 1, "Patching 1 track in a 2,000-song playlist must do 1 lookup, not 2,000")

        let reference = PlaylistRows(of: playlistIDs) { store.sharedSong(by: $0) }
        XCTAssertEqual(patched.rows.map(\.track), reference.rows.map(\.track))
        XCTAssertEqual(patched.songs.map(\.song), reference.songs.map(\.song))
        XCTAssertEqual(patched.seconds, reference.seconds, accuracy: 0.001)

        let patchedArranged = page.rows(as: sortedOrder)
        let referenceArranged = PlaylistSongOrder.arrange(reference.rows, as: sortedOrder, id: \.id.song)
        XCTAssertEqual(patchedArranged.map(\.track), referenceArranged.map(\.track))

        // After a full reload, patchedTrackIDs returns nil and PlaylistPageRows performs a clean full rebuild.
        await store.reload()
        _ = fetch()
        XCTAssertEqual(lookups, playlistIDs.count)
    }

    func testOverlapCountAvoidsFullPlaylistSetAllocationAndMatchesExactDuplicates() {
        let playlistIDs = (0..<20_000).map { _ in UUID() }

        // 1 song already at index 0 -> 1 set insert, 1 scan step.
        var setInserts = 0
        var scanSteps = 0
        let firstHit = MobileLibraryStore.overlapCount(
            in: playlistIDs,
            for: [playlistIDs[0]],
            onSetInsert: { setInserts += 1 },
            onScanStep: { scanSteps += 1 }
        )
        XCTAssertEqual(firstHit, 1)
        XCTAssertEqual(setInserts, 1, "Must build Set on the 1-song candidate list, not the 20k playlist")
        XCTAssertEqual(scanSteps, 1, "Must exit early once all unique candidates are found")

        // 12-song album with duplicates + missing songs matches naive Set(playlistIDs) exactly.
        let candidates = [
            playlistIDs[10], playlistIDs[10], playlistIDs[5_000], UUID(), playlistIDs[19_999],
            UUID(), playlistIDs[5_000], UUID(), playlistIDs[42], UUID(), UUID(), UUID()
        ]
        setInserts = 0
        scanSteps = 0
        let albumHit = MobileLibraryStore.overlapCount(
            in: playlistIDs,
            for: candidates,
            onSetInsert: { setInserts += 1 },
            onScanStep: { scanSteps += 1 }
        )
        let expectedAlbumHit = {
            let s = Set(playlistIDs)
            return candidates.reduce(0) { $0 + (s.contains($1) ? 1 : 0) }
        }()
        XCTAssertEqual(albumHit, expectedAlbumHit)
        XCTAssertEqual(setInserts, candidates.count, "Set size must stay bounded by the 12-song album")

        // Candidate list larger than playlist -> builds Set on the smaller playlist side.
        let smallPlaylist = Array(playlistIDs.prefix(5))
        setInserts = 0
        let reverseHit = MobileLibraryStore.overlapCount(
            in: smallPlaylist,
            for: candidates,
            onSetInsert: { setInserts += 1 }
        )
        XCTAssertEqual(reverseHit, 0)
        XCTAssertEqual(setInserts, smallPlaylist.count)
    }

    func testAlbumGridSurgicalPatchUsesIndexMapInConstantSteps() async throws {
        let tracks = (0..<1_200).map { i in
            Track(
                filePath: "/Music/\(i / 12)/\(i).flac",
                format: .flac,
                durationSeconds: 180,
                isLossless: true,
                title: "Song \(i)",
                artists: ["Artist \(i / 12)"],
                album: "Album \(i / 12)",
                rating: 0,
                isLoved: false
            )
        }
        let store = try await makeStore(tracks)
        let albums = store.groupedAlbums
        XCTAssertEqual(albums.count, 100)
        var indexByID: [String: Int] = Dictionary(minimumCapacity: albums.count)
        for (i, album) in albums.enumerated() { indexByID[album.id] = i }
        let query = AlbumGridQuery(filter: .all, sort: .artist, version: store.searchIndexVersion, search: "")
        store.cachedAlbumGridResult = MobileLibraryStore.CachedAlbumGridResult(
            query: query,
            albums: albums,
            anchors: [],
            indexByID: indexByID
        )

        let target = tracks[555]
        store.applySurgicalTrackPatches(trackIDs: [target.id], refreshSmartPlaylists: false) {
            $0.isLoved = true
            $0.rating = 80
        }

        XCTAssertEqual(store.lastAlbumGridPatchStepsForTesting, 1, "Indexed album grid patch must be O(1), not O(albums)")
        let patchedAlbum = try XCTUnwrap(store.cachedAlbumGridResult?.albums.first { $0.tracks.contains { $0.id == target.id } })
        let patchedTrack = try XCTUnwrap(patchedAlbum.tracks.first { $0.id == target.id })
        XCTAssertTrue(patchedTrack.isLoved)
        XCTAssertEqual(patchedTrack.rating, 80)
    }

    func testResumeOnlyPatchSkipsGroupCopiesAndAllLovedTracksRescan() async throws {
        let tracks = (0..<1_200).map { i in
            Track(
                filePath: "/Music/Rock/\(i / 12)/\(i).flac",
                format: .flac,
                durationSeconds: 200,
                isLossless: true,
                title: "Song \(i)",
                artists: ["Artist \(i / 40)"],
                album: "Album \(i / 12)",
                genres: ["Rock"],
                rating: 0,
                isLoved: i % 20 == 0
            )
        }
        let store = try await makeStore(tracks)
        let initialLoved = store.allLovedTracks
        XCTAssertEqual(initialLoved.count, 60)
        XCTAssertEqual(store.allLovedTracksScanCountForTesting, 1)

        // Pure resume-position tick (every ~10s during playback) must not scan the 1,200-song Rock genre or rescan allLovedTracks.
        let nonLoved = try XCTUnwrap(tracks.first { !$0.isLoved })
        store.applySurgicalTrackPatches(trackIDs: [nonLoved.id], refreshSmartPlaylists: false) {
            $0.resumePositionSeconds = 60
        }
        XCTAssertEqual(store.lastSurgicalGroupPatchStepsForTesting, 0, "Resume-only tick must skip genre/artist/album copies")
        XCTAssertEqual(store.lastAlbumGridPatchStepsForTesting, 0)
        XCTAssertEqual(store.allLovedTracks.count, 60)
        XCTAssertEqual(store.allLovedTracksScanCountForTesting, 1, "Resume-only tick must not invalidate allLovedTracks")

        let continueItem = HomeSectionItem(kind: .continueListening, isVisible: true)
        XCTAssertTrue(store.tracks(forSection: continueItem).contains { $0.id == nonLoved.id })

        // Rating-only patch on a non-loved track must also not trigger a full-library allLovedTracks rescan.
        store.applySurgicalTrackPatches(trackIDs: [nonLoved.id], refreshSmartPlaylists: false) {
            $0.rating = 100
        }
        XCTAssertEqual(store.allLovedTracks.count, 60)
        XCTAssertEqual(store.allLovedTracksScanCountForTesting, 1, "Non-love patch must not rescan all tracks for allLovedTracks")

        // Loving the track invalidates and updates allLovedTracks accurately.
        store.applySurgicalTrackPatches(trackIDs: [nonLoved.id], refreshSmartPlaylists: false) {
            $0.isLoved = true
        }
        XCTAssertEqual(store.allLovedTracks.count, 61)
        XCTAssertEqual(store.allLovedTracksScanCountForTesting, 2)
        XCTAssertTrue(store.allLovedTracks.contains { $0.id == nonLoved.id })
    }
}


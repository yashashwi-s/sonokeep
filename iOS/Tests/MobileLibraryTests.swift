import CoreGraphics
import ImageIO
import SonoKeepCore
import SonoKeepIntegrations
import SonoKeepMetadata
import UIKit
import UniformTypeIdentifiers
import XCTest
@testable import SonoKeep

final class MobileLibraryTests: XCTestCase {

    // MARK: - Helpers

    private func makeIsolatedDefaults() -> UserDefaults {
        let suiteName = "audio.sonokeep.tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
        return defaults
    }

    private func makeTempDirectory() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("SonoKeepMobileTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func makeSyntheticPNG(width: Int, height: Int, r: UInt8, g: UInt8, b: UInt8) throws -> Data {
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        for idx in stride(from: 0, to: pixels.count, by: 4) {
            pixels[idx] = r
            pixels[idx + 1] = g
            pixels[idx + 2] = b
            pixels[idx + 3] = 255
        }
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: &pixels,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ), let cgImage = ctx.makeImage() else {
            XCTFail("Failed to build synthetic CGImage")
            return Data()
        }
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else {
            XCTFail("Failed to create CGImageDestination")
            return Data()
        }
        CGImageDestinationAddImage(dest, cgImage, nil)
        XCTAssertTrue(CGImageDestinationFinalize(dest))
        return data as Data
    }

    private func makeTrack(
        id: UUID = UUID(),
        title: String,
        artists: [String],
        album: String,
        albumArtists: [String] = [],
        genres: [String] = ["Jazz"],
        composers: [String] = [],
        trackNumber: Int? = 1,
        trackTotal: Int? = nil,
        discNumber: Int? = 1,
        discTotal: Int? = 1,
        year: Int? = 1959,
        durationSeconds: Double = 240,
        isCompilation: Bool = false,
        format: AudioFormat = .flac,
        isLossless: Bool = true,
        sampleRate: Int = 96000,
        bitDepth: Int = 24,
        playCount: Int = 0,
        isLoved: Bool = false,
        rating: Int = 0,
        lyricsPlain: String? = nil,
        filePath: String? = nil,
        sourceID: UUID? = nil,
        albumType: String? = nil
    ) -> Track {
        Track(
            id: id,
            sourceID: sourceID,
            filePath: filePath ?? "/Music/\(albumArtists.first ?? artists.first ?? "Artist")/\(album)/\(title).flac",
            format: format,
            codecName: format.displayName,
            sampleRate: sampleRate,
            bitDepth: bitDepth,
            durationSeconds: durationSeconds,
            isLossless: isLossless,
            lyricsPlain: lyricsPlain,
            title: title,
            artists: artists,
            album: album,
            albumArtists: albumArtists,
            genres: genres,
            trackNumber: trackNumber,
            trackTotal: trackTotal,
            discNumber: discNumber,
            discTotal: discTotal,
            year: year,
            isCompilation: isCompilation,
            composers: composers,
            rating: rating,
            playCount: playCount,
            isLoved: isLoved,
            albumType: albumType
        )
    }

    // MARK: - 1. Off-Main-Thread Artwork Cache & Downscaling

    func testArtworkCacheDownscalesExactPixelsAndExtractsSubtleTint() async throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }

        let db = try LibraryDatabase.inMemory()
        let cache = MobileArtworkCache(
            cacheDirectory: dir,
            memoryLimitBytes: 8 * 1024 * 1024,
            countLimit: 64,
            database: db
        )

        let pngData = try makeSyntheticPNG(width: 1024, height: 1024, r: 42, g: 118, b: 176)
        let dims = try XCTUnwrap(cache.storeArtworkData(pngData))
        XCTAssertEqual(dims.width, 1024)
        XCTAssertEqual(dims.height, 1024)

        let downscaled = await cache.loadImage(artworkHash: dims.sha256, maxPixelSize: 120)
        let image = try XCTUnwrap(downscaled)
        let cg = try XCTUnwrap(image.cgImage)
        XCTAssertLessThanOrEqual(cg.width, 128)
        XCTAssertLessThanOrEqual(cg.height, 128)

        // Synchronous memory hit on second read
        XCTAssertNotNil(cache.cachedImage(forHash: dims.sha256, maxPixelSize: 120))

        // Dominant subtle accent tint extraction
        let tint = await cache.dominantTint(artworkHash: dims.sha256)
        XCTAssertNotNil(tint)

        // Reloads cleanly from disk after memory cache eviction
        cache.clearMemoryCache()
        XCTAssertNil(cache.cachedImage(forHash: dims.sha256, maxPixelSize: 120))
        let reloaded = await cache.loadImage(artworkHash: dims.sha256, maxPixelSize: 120)
        XCTAssertNotNil(reloaded)
    }

    // MARK: - 2. Album Grouping (Multi-Disc Unified, Release Types Separated)

    @MainActor
    func testAlbumGrouperUnifiesMultiDiscAndSeparatesReleaseTypes() async throws {
        let db = try LibraryDatabase.inMemory()
        let cacheDir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: cacheDir) }

        // Multi-disc studio album with guest artist variation and dirty "(Disc 2)" suffix
        let disc1Track = makeTrack(
            title: "Speak to Me",
            artists: ["Pink Floyd"],
            album: "The Wall (Disc 1)",
            albumArtists: ["Pink Floyd"],
            trackNumber: 1,
            discNumber: 1,
            discTotal: 2,
            durationSeconds: 300
        )
        let disc2Track = makeTrack(
            title: "Comfortably Numb",
            artists: ["Pink Floyd feat. Guest"],
            album: "The Wall (Disc 2)",
            albumArtists: ["Pink Floyd"],
            trackNumber: 6,
            discNumber: 2,
            discTotal: 2,
            durationSeconds: 380
        )

        // Single (1 track)
        let singleTrack = makeTrack(
            title: "Midnight Signal",
            artists: ["Nova"],
            album: "Midnight Signal (Single)",
            albumArtists: ["Nova"],
            trackNumber: 1,
            trackTotal: 1,
            durationSeconds: 215
        )

        // EP (4 short tracks)
        let epTracks = (1...4).map { (idx: Int) in
            makeTrack(
                title: "Sketch \(idx)",
                artists: ["Kira"],
                album: "Morning Sketches EP",
                albumArtists: ["Kira"],
                trackNumber: idx,
                trackTotal: 4,
                durationSeconds: 200
            )
        }

        // Compilation (Various Artists)
        let comp1 = makeTrack(
            title: "Track A",
            artists: ["Artist One"],
            album: "Late Night Jazz Sessions",
            albumArtists: ["Various Artists"],
            trackNumber: 1,
            isCompilation: true
        )
        let comp2 = makeTrack(
            title: "Track B",
            artists: ["Artist Two"],
            album: "Late Night Jazz Sessions",
            albumArtists: ["Various Artists"],
            trackNumber: 2,
            isCompilation: true
        )

        try await db.upsertTracks([disc1Track, disc2Track, singleTrack, comp1, comp2] + epTracks)

        let store = MobileLibraryStore(
            database: db,
            artworkCache: MobileArtworkCache(cacheDirectory: cacheDir, database: db),
            userDefaults: makeIsolatedDefaults()
        )
        await store.reload()

        // Multi-disc stays unified as exactly ONE album
        let wallAlbums = store.groupedAlbums.filter { $0.title == "The Wall" }
        XCTAssertEqual(wallAlbums.count, 1)
        XCTAssertEqual(wallAlbums.first?.discCount, 2)
        XCTAssertEqual(wallAlbums.first?.trackCount, 2)
        XCTAssertEqual(wallAlbums.first?.releaseType, .album)

        // Release types stay cleanly separated
        let byType = Dictionary(grouping: store.groupedAlbums, by: \.releaseType)
        XCTAssertEqual(byType[.album]?.count, 1)
        XCTAssertEqual(byType[.ep]?.count, 1)
        XCTAssertEqual(byType[.single]?.count, 1)
        XCTAssertEqual(byType[.compilation]?.count, 1)
    }

    @MainActor
    func testAlbumIsStillFoundThroughItsSongAfterRename() async throws {
        let db = try LibraryDatabase.inMemory()
        let cacheDir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: cacheDir) }
        try await db.upsertTracks((1...3).map { makeTrack(title: "Song \($0)", artists: ["Tess"], album: "Low Tyde", trackNumber: $0) })
        let store = MobileLibraryStore(
            database: db, artworkCache: MobileArtworkCache(cacheDirectory: cacheDir, database: db), userDefaults: makeIsolatedDefaults()
        )
        await store.reload()
        let old = try XCTUnwrap(store.groupedAlbums.first)
        var draft = MobileTagEditDraft()
        draft.album = .set("Low Tide")
        try await store.applyTagEdits(draft, to: old.tracks.map(\.id))
        XCTAssertNil(store.album(by: old.id))
        XCTAssertEqual(store.album(containing: old.tracks[0].id)?.title, "Low Tide")
    }

    // MARK: - 3. Rating, Loved, Tag & Artwork Editing (Sync Metadata + Change Log)

    @MainActor
    func testRatingLovedAndBatchTagEditsRecordSyncMetadataAndChangeLog() async throws {
        let db = try LibraryDatabase.inMemory()
        let cacheDir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: cacheDir) }

        let t1 = makeTrack(title: "So What", artists: ["Miles Davis"], album: "Kind of Blue", trackNumber: 1)
        let t2 = makeTrack(title: "Freddie Freeloader", artists: ["Miles Davis"], album: "Kind of Blue", trackNumber: 2)
        try await db.upsertTracks([t1, t2])

        let baselineSeq = try await db.latestChangeLogSeq()

        let store = MobileLibraryStore(
            database: db,
            artworkCache: MobileArtworkCache(cacheDirectory: cacheDir, database: db),
            userDefaults: makeIsolatedDefaults()
        )
        await store.reload()

        // Love & 5-star rate t1
        await store.setLoved(true, for: [t1.id])
        await store.setStarRating(5, for: [t1.id])

        let afterStats = try XCTUnwrap(store.track(by: t1.id))
        XCTAssertTrue(afterStats.isLoved)
        XCTAssertNotNil(afterStats.lovedUpdatedAt)
        XCTAssertEqual(afterStats.rating, 100)
        XCTAssertNotNil(afterStats.ratingUpdatedAt)

        // Batch edit Genre, Year, and replace Artwork on both tracks without overwriting individual Titles
        let coverPNG = try makeSyntheticPNG(width: 512, height: 512, r: 194, g: 67, b: 14)
        var draft = MobileTagEditDraft()
        draft.genres = .set(["Modal Jazz"])
        draft.year = .set(1959)
        draft.replacementArtworkData = coverPNG
        try await store.applyTagEdits(draft, to: [t1.id, t2.id])

        let updated1 = try XCTUnwrap(store.track(by: t1.id))
        let updated2 = try XCTUnwrap(store.track(by: t2.id))
        XCTAssertEqual(updated1.title, "So What")
        XCTAssertEqual(updated2.title, "Freddie Freeloader")
        XCTAssertEqual(updated1.genres, ["Modal Jazz"])
        XCTAssertEqual(updated2.genres, ["Modal Jazz"])
        XCTAssertTrue(updated1.userEditedFields.contains(TrackMetadataField.genre.rawValue))
        XCTAssertTrue(updated1.userEditedFields.contains(TrackMetadataField.artwork.rawValue))
        XCTAssertNotNil(updated1.tagsUpdatedAt)
        XCTAssertNotNil(updated1.artworkHash)
        XCTAssertEqual(updated1.artworkHash, updated2.artworkHash)

        let changes = try await db.fetchChangeLog(afterSeq: baselineSeq)
        XCTAssertTrue(changes.contains(where: { $0.op == .loved && $0.entityID == t1.id.uuidString }))
        XCTAssertTrue(changes.contains(where: { $0.op == .rating && $0.entityID == t1.id.uuidString }))
        XCTAssertTrue(changes.contains(where: { $0.op == .tagEdit && $0.entityID == t1.id.uuidString }))
        XCTAssertTrue(changes.contains(where: { $0.op == .tagEdit && $0.entityID == t2.id.uuidString }))
        XCTAssertTrue(changes.contains(where: { $0.entityType == .artwork }))
    }

    @MainActor
    func testClassicalEditsAreSentToTheMac() async throws {
        let db = try LibraryDatabase.inMemory()
        let cacheDir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: cacheDir) }
        let track = makeTrack(title: "Allegro", artists: ["Orchestra"], album: "Nine", trackNumber: 1)
        try await db.upsertTracks([track])
        let baseline = try await db.latestChangeLogSeq()
        let store = MobileLibraryStore(
            database: db,
            artworkCache: MobileArtworkCache(cacheDirectory: cacheDir, database: db),
            userDefaults: makeIsolatedDefaults()
        )
        await store.reload()
        var draft = MobileTagEditDraft()
        draft.work = .set("Symphony No. 9")
        draft.conductors = .set(["Clara Hoffmann"])
        try await store.applyTagEdits(draft, to: [track.id])

        let logged = try await db.fetchChangeLog(afterSeq: baseline)
        let entry = try XCTUnwrap(logged.first { $0.op == .tagEdit })
        let edit = try JSONDecoder().decode(SyncTrackTagEdit.self, from: Data(entry.payloadJSON.utf8))
        XCTAssertEqual(edit.userEditedFields, ["work", "conductor"])
        XCTAssertEqual(edit.work, "Symphony No. 9")
        XCTAssertEqual(edit.conductors, ["Clara Hoffmann"])
    }

    @MainActor
    func testARatingGivenDuringADownloadIsKept() {
        var fromMac = makeTrack(title: "Old title", artists: ["A"], album: "B", trackNumber: 1)
        fromMac.rating = 40
        fromMac.ratingUpdatedAt = Date(timeIntervalSince1970: 100)
        fromMac.isLoved = true
        fromMac.lovedUpdatedAt = Date(timeIntervalSince1970: 500)
        var onPhone = fromMac
        onPhone.rating = 100
        onPhone.ratingUpdatedAt = Date(timeIntervalSince1970: 200)
        onPhone.isLoved = false
        onPhone.lovedUpdatedAt = Date(timeIntervalSince1970: 300)
        onPhone.title = "Corrected title"
        onPhone.userEditedFields = ["title"]
        onPhone.tagsUpdatedAt = Date(timeIntervalSince1970: 400)

        MobileSyncScheduler.keepNewerPhoneEdits(from: onPhone, in: &fromMac)
        XCTAssertEqual(fromMac.rating, 100, "The newer rating wins")
        XCTAssertTrue(fromMac.isLoved, "The Mac's love is newer")
        XCTAssertEqual(fromMac.title, "Corrected title")
        XCTAssertEqual(fromMac.userEditedFields, ["title"])
    }

    @MainActor
    func testRatingsAndNewSongsSurviveRefreshes() async throws {
        let db = try LibraryDatabase.inMemory()
        let cacheDir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: cacheDir) }
        let songs = (1...400).map { makeTrack(title: "Song \($0)", artists: ["A"], album: "B", trackNumber: $0) }
        try await db.upsertTracks(songs)
        let store = MobileLibraryStore(
            database: db,
            artworkCache: MobileArtworkCache(cacheDirectory: cacheDir, database: db),
            userDefaults: makeIsolatedDefaults()
        )
        await store.reload()

        for round in 1...5 {
            let refresh = Task { await store.reload() }
            try await Task.sleep(for: .milliseconds(Double(round) * 4))
            await store.setRawRating(round * 20, for: [songs[round].id])
            await refresh.value
            XCTAssertEqual(store.track(by: songs[round].id)?.rating, round * 20)
        }

        // A burst of changes, one per song, still ends with every song visible.
        for number in 401...420 {
            try await db.upsertTrack(makeTrack(title: "Song \(number)", artists: ["A"], album: "B", trackNumber: number))
            NotificationCenter.default.post(name: .sonoKeepMobileLibraryDidChange, object: nil)
        }
        await eventually(within: 20) { store.tracks.count >= 420 }
        XCTAssertEqual(store.tracks.count, 420)
    }

    // MARK: - 4. Manual & Smart Playlists + Customizable Home + Folders + Listening Stats

    @MainActor
    func testMobilePlaylistChangesKeepUnavailableSlotsAndNestedRules() async throws {
        let db = try LibraryDatabase.inMemory()
        let cache = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: cache) }
        let store = MobileLibraryStore(database: db,
                                       artworkCache: MobileArtworkCache(cacheDirectory: cache, database: db),
                                       userDefaults: makeIsolatedDefaults())
        let a = makeTrack(title: "One", artists: ["The Players"], album: "Blue", genres: ["Jazz"])
        let b = makeTrack(title: "Two", artists: ["The Players"], album: "Blue", genres: ["Rock"])
        try await db.upsertTracks([a, b])
        await store.reload()
        let missing = UUID()
        var list = try await store.createManualPlaylist(name: "Mix", trackIDs: [a.id, missing, b.id, a.id])
        try await store.moveTracks(from: [1], to: 0, inManualPlaylist: list.id)
        XCTAssertEqual(store.manualPlaylist(by: list.id)?.trackIDs, [b.id, missing, a.id, a.id])
        try await store.removeTracks(at: [1], fromManualPlaylist: list.id)
        list.name = "Retitled"
        try await store.updateManualPlaylistDetails(list)
        XCTAssertEqual(store.manualPlaylist(by: list.id)?.trackIDs, [b.id, missing, a.id])
        do {
            try await store.removeTracks(at: [0], fromManualPlaylist: list.id, expectedTrackIDs: list.trackIDs)
            XCTFail("A stale view must not delete a different song")
        } catch {
            XCTAssertEqual(store.manualPlaylist(by: list.id)?.trackIDs, [b.id, missing, a.id])
        }

        let either = SmartRuleGroup(matchMode: .any, children: [
            .predicate(SmartRulePredicate(field: .genre, op: .equals, value: "Jazz")),
            .predicate(SmartRulePredicate(field: .genre, op: .equals, value: "Soul"))
        ])
        let root = SmartRuleGroup(matchMode: .all, children: [
            .predicate(SmartRulePredicate(field: .artist, op: .contains, value: "Players")), .group(either)
        ])
        let smart = SmartPlaylist(name: "Jazz or Soul", rootGroup: root)
        XCTAssertTrue(SmartRuleRows.canSave(root))
        XCTAssertFalse(SmartRuleRows.canSave(SmartRuleGroup(children: [.group(SmartRuleGroup())])))
        let invalid = SmartRulePredicate(field: .rating, op: .between, value: "20")
        XCTAssertFalse(SmartRuleRows.canSave(SmartRuleGroup(children: [.predicate(invalid)])))
        try await store.upsertSmartPlaylist(smart)
        let saved = try XCTUnwrap(store.smartPlaylist(by: smart.id))
        XCTAssertEqual(saved.rootGroup, root)
        let count = await store.smartPlaylistPreviewCount(saved)
        XCTAssertEqual(count, 1)
        XCTAssertEqual(store.tracks(for: saved).map(\.id), [a.id])
    }

    @MainActor
    func testPlaylistsHomeCustomizationFoldersAndOnDeviceStats() async throws {
        let db = try LibraryDatabase.inMemory()
        let cacheDir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: cacheDir) }
        let defaults = makeIsolatedDefaults()

        let linkedSource = LibrarySource(name: "USB FLAC", rootPath: "/Volumes/Music")
        try await db.upsertSource(linkedSource)

        let t1 = makeTrack(
            title: "Blue in Green",
            artists: ["Miles Davis"],
            album: "Kind of Blue",
            genres: ["Jazz"],
            composers: ["Bill Evans"],
            isLoved: true,
            rating: 100,
            filePath: "/Volumes/Music/Jazz/Kind of Blue/03 Blue in Green.flac",
            sourceID: linkedSource.id
        )
        let t2 = makeTrack(
            title: "Airbag",
            artists: ["Radiohead"],
            album: "OK Computer",
            genres: ["Alternative"],
            composers: ["Thom Yorke"],
            isLoved: false,
            rating: 80,
            filePath: "/Volumes/Music/Rock/OK Computer/01 Airbag.flac",
            sourceID: linkedSource.id
        )
        try await db.upsertTracks([t1, t2])
        try await db.insertPlayHistoryEntry(PlayHistoryEntry(
            trackID: t1.id,
            trackTitle: t1.title,
            artistDisplay: t1.artistDisplay,
            album: t1.album,
            durationPlayedSeconds: 327,
            completed: true
        ))

        let store = MobileLibraryStore(
            database: db,
            artworkCache: MobileArtworkCache(cacheDirectory: cacheDir, database: db),
            userDefaults: defaults
        )
        await store.reload()

        // On-device listening stats
        XCTAssertEqual(store.playHistoryStats.totalPlays, 1)
        XCTAssertEqual(store.playHistoryStats.topTracks.first?.trackID, t1.id)

        // Hierarchical folder tree preserves linked source and nested folders
        XCTAssertEqual(store.folders.count, 1)
        XCTAssertEqual(store.folders.first?.name, "USB FLAC")
        XCTAssertEqual(store.folders.first?.subfolders.map(\.name), ["Jazz", "Rock"])
        XCTAssertEqual(store.folders.first?.totalTrackCount, 2)

        // Manual playlist create + reorder + delete
        let manual = try await store.createManualPlaylist(name: "Late Night", trackIDs: [t1.id, t2.id])
        XCTAssertEqual(store.manualPlaylists.count, 1)
        try await store.moveTracks(from: IndexSet(integer: 1), to: 0, inManualPlaylist: manual.id)
        XCTAssertEqual(store.manualPlaylist(by: manual.id)?.trackIDs, [t2.id, t1.id])

        // Smart playlist using shared SmartPlaylistEvaluator rules
        let smart = SmartPlaylist(
            name: "Loved Jazz",
            rootGroup: SmartRuleGroup(
                matchMode: .all,
                children: [
                    .predicate(SmartRulePredicate(field: .isLoved, op: .isTrue, value: "true")),
                    .predicate(SmartRulePredicate(field: .genre, op: .equals, value: "Jazz"))
                ]
            )
        )
        try await store.upsertSmartPlaylist(smart)
        XCTAssertEqual(store.tracks(for: smart).map(\.id), [t1.id])

        // Home section customization persists cleanly
        var config = store.homeConfig
        config.addSmartPlaylist(id: smart.id, title: smart.name)
        config.addGenre("Jazz")
        config.move(fromOffsets: IndexSet(integer: config.sections.count - 1), toOffset: 0)
        store.updateHomeConfig(config)

        let reloadedStore = MobileLibraryStore(
            database: db,
            artworkCache: MobileArtworkCache(cacheDirectory: cacheDir, database: db),
            userDefaults: defaults
        )
        XCTAssertEqual(reloadedStore.homeConfig.sections.first?.kind, .genre("Jazz"))
        XCTAssertTrue(reloadedStore.homeConfig.sections.contains(where: { $0.kind == .smartPlaylist(smart.id) }))
    }

    // MARK: - 5. Fuzzy Search Accuracy & 50k-Track Latency

    @MainActor
    func testFuzzySearchHandlesTyposAccentsLeadingTheAndLyrics() async throws {
        let db = try LibraryDatabase.inMemory()
        let cacheDir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: cacheDir) }

        let tracks = [
            makeTrack(
                title: "Clair de Lune",
                artists: ["Claude Debussy"],
                album: "Suite bergamasque",
                composers: ["Claude Debussy"]
            ),
            makeTrack(
                title: "Here Comes the Sun",
                artists: ["The Beatles"],
                album: "Abbey Road",
                lyricsPlain: "Little darling, it has been a long cold lonely winter"
            ),
            makeTrack(
                title: "Jóga",
                artists: ["Björk"],
                album: "Homogenic"
            )
        ]
        try await db.upsertTracks(tracks)

        let store = MobileLibraryStore(
            database: db,
            artworkCache: MobileArtworkCache(cacheDirectory: cacheDir, database: db),
            userDefaults: makeIsolatedDefaults()
        )
        await store.reload()

        // Leading "the" ignored
        let beatlesRes = await store.search(query: "beatles")
        XCTAssertTrue(beatlesRes.artists.contains(where: { $0.name == "The Beatles" }))

        // Diacritic folding
        let bjorkRes = await store.search(query: "bjork joga")
        XCTAssertTrue(bjorkRes.songs.contains(where: { $0.title == "Jóga" }))

        // Small typo in composer
        let typoRes = await store.search(query: "debusy")
        XCTAssertTrue(typoRes.composers.contains(where: { $0.name == "Claude Debussy" }))

        // Lyrics search with snippet
        let lyricRes = await store.search(query: "lonely winter")
        XCTAssertTrue(lyricRes.lyricsMatches.contains(where: { $0.title == "Here Comes the Sun" }))
        XCTAssertNotNil(lyricRes.lyricsMatches.first?.matchedLyricSnippet)
    }

    func testFuzzySearchIndexScalesTo50kTracksUnderBudget() {
        var records: [FuzzyTrackRecord] = []
        records.reserveCapacity(50_000)
        for i in 0..<50_000 {
            records.append(FuzzyTrackRecord(
                id: UUID(),
                title: i == 42_123 ? "Bohemian Rhapsody" : "Track Number \(i)",
                artist: i == 42_123 ? "Queen" : "Artist \(i % 1200)",
                album: i == 42_123 ? "A Night at the Opera" : "Album \(i % 4500)",
                albumArtist: i == 42_123 ? "Queen" : "Artist \(i % 1200)"
            ))
        }

        let index = FuzzyLibrarySearchIndex(tracks: records)
        let results = index.search(query: "bohemien rapsody")
        XCTAssertEqual(results.songs.first?.title, "Bohemian Rhapsody")
        XCTAssertLessThan(results.elapsedMilliseconds, timeLimit(50), "Expected fast fuzzy search on 50k tracks (got \(results.elapsedMilliseconds) ms)")
    }

    // MARK: - 6. Supporter Store & Zero Functional Feature Gating

    /// "Purchase is pending approval." stayed on the page after the purchase had been approved.
    @MainActor
    func testAnApprovedPurchaseClearsTheMessageFromBefore() async {
        let manager = SupporterStoreManager(
            userDefaults: makeIsolatedDefaults(), initialEntitlement: .free, startStoreKitListeners: false
        )
        var prefs = CosmeticPreferences()
        _ = await manager.applyAppIcon(.braunDial, updating: &prefs)
        XCTAssertNotNil(manager.statusMessage)
        manager.setEntitlementForTesting(SupporterEntitlement(isSupporter: true))
        XCTAssertNil(manager.statusMessage)
    }

    @MainActor
    func testSupporterUnlocksCosmeticsOnlyAndAllFiveMacAccentsStayFree() {
        let manager = SupporterStoreManager(
            userDefaults: makeIsolatedDefaults(),
            initialEntitlement: .free,
            startStoreKitListeners: false
        )

        // All 5 Mac accents are permanently free
        XCTAssertEqual(CosmeticPreferences.freeAccents, [.system, .vermilion, .slateBlue, .forest, .graphite])
        XCTAssertEqual(SupporterProduct.productID, "audio.sonokeep.supporter")
        XCTAssertTrue(SupporterProduct.isFamilyShareable)

        // Zero functional features are gated
        for feature in MobileFunctionalFeature.allCases {
            XCTAssertTrue(manager.isFunctionalFeatureUnlocked(feature), "\(feature) must always be free")
        }

        // Supporter cosmetics remain locked until entitled
        var prefs = CosmeticPreferences(
            freeTheme: .studio,
            freeAccent: .vermilion,
            supporterTheme: .midnightOLED,
            supporterAccent: .amber,
            appIcon: .braunDial,
            nowPlayingStyle: .vinylDisc
        )
        XCTAssertNil(prefs.activeSupporterTheme(entitlement: manager.entitlement))
        XCTAssertNil(prefs.activeSupporterAccent(entitlement: manager.entitlement))
        XCTAssertEqual(prefs.effectiveAppIcon(entitlement: manager.entitlement), .standard)
        XCTAssertEqual(prefs.effectiveNowPlayingStyle(entitlement: manager.entitlement), .standard)

        // Unlocking Supporter enables cosmetic preferences only
        manager.setEntitlementForTesting(SupporterEntitlement(isSupporter: true, purchasedAt: Date(), transactionID: "tx-1", isFamilyShared: true))
        XCTAssertEqual(prefs.activeSupporterTheme(entitlement: manager.entitlement), .midnightOLED)
        XCTAssertEqual(prefs.activeSupporterAccent(entitlement: manager.entitlement), .amber)
        XCTAssertEqual(prefs.effectiveAppIcon(entitlement: manager.entitlement), .braunDial)
        XCTAssertEqual(prefs.effectiveNowPlayingStyle(entitlement: manager.entitlement), .vinylDisc)

        // Modifying free accent works identically regardless of Supporter status
        prefs.freeAccent = .slateBlue
        XCTAssertEqual(prefs.freeAccent, .slateBlue)
    }

    func testAllUsedMobileSFSymbolsExistInUIKit() {
        var symbolNames: [String] = [
            // Core player, transport & navigation
            "list.bullet.rectangle",
            "shuffle",
            "repeat",
            "repeat.1",
            "quote.bubble",
            "quote.bubble.fill",
            "slider.vertical.3",
            "slider.horizontal.3",
            "moon",
            "moon.fill",
            "moon.zzz",
            "moon.zzz.fill",
            "speaker.wave.2.fill",
            "waveform",
            "square.on.square",
            "star",
            "hand.raised",
            "heart",
            "heart.fill",
            "chevron.down",
            "chevron.up",
            "chevron.left",
            "chevron.right",
            "macwindow.badge.plus",
            "rectangle.grid.2x2",
            "laptopcomputer.and.iphone",
            "ellipsis.circle",
            "tag",
            // Wave M (Gatefold, Hold Bench, Rehearsal, Session Lines, Sound Map)
            "book.pages",
            "minus",
            "plus",
            "ellipsis",
            "arrow.right",
            "scope",
            "pin.fill",
            "stop.fill",
            "ear",
            // Wave N (Night Contour, Ear-Match, Pressing Forensics, Annotated Folio, Travel Vault)
            "moon.stars",
            "ear.and.waveform",
            "checkmark.shield",
            "bookmark.square",
            "externaldrive.badge.checkmark",
            "book",
            "pencil",
            "trash",
            "doc.richtext",
            "curlybraces",
            "lock.fill",
            "shield.lefthalf.filled",
            "play.fill",
            "pin",
            "play.circle",
            "square.and.arrow.up",
            "doc.on.doc",
            "arrow.counterclockwise",
            "dial.low",
            "plus.circle",
            "checklist",
            "checkmark.seal.fill",
            "checkmark.circle.fill",
            "exclamationmark.triangle.fill",
            // Widgets, Live Activity & Control Center
            "music.note",
            "music.note.list",
            "pause.fill",
            "forward.fill",
            "backward.fill",
            "clock",
            "magnifyingglass",
            "play.square.stack",
            "bookmark.fill",
            "slider.horizontal.below.rectangle",
            "gearshape.2",
            // Popover, Design, CarPlay & Supporter showcase
            "info.circle",
            "checkmark",
            "textformat.abc",
            "hifispeaker",
            "antenna.radiowaves.left.and.right",
            "rectangle.split.3x1",
            "wifi",
            "paintpalette",
            "textformat",
            "photo.artframe",
            "text.insert",
            "guitars",
            "music.quarternote.3",
            "music.mic",
            "square.stack",
            "folder"
        ]
        symbolNames.append(contentsOf: HomeSectionConfig.default.sections.map(\.kind.systemImage))
        symbolNames.append(contentsOf: HomeSectionKind.allBuiltInKinds.map(\.systemImage))
        symbolNames.append(contentsOf: MobileLibraryCategory.allCases.map(\.systemImage))
        symbolNames.append(contentsOf: IPadNowPlayingPanel.allCases.map(\.systemImage))
        symbolNames.append(contentsOf: AudioOutputRouteKind.allCases.map(\.systemImage))
        symbolNames.append(contentsOf: MobileWaveNInstrument.allCases.map(\.systemImage))
        symbolNames.append(contentsOf: LinkedFolderProviderKind.allCases.map(\.systemImage))
        symbolNames.append(contentsOf: AlternateAppIcon.allCases.map(MobileCosmeticColors.appIconSymbol(for:)))

        for name in Set(symbolNames) {
            XCTAssertNotNil(UIImage(systemName: name), "SF Symbol '\(name)' does not exist in UIKit")
        }
    }

    func testFuzzySearchTwoWordTypoFindsHarborNightAndRelevantLyricSnippet() {
        let harborNightID = UUID()
        let morningLightID = UUID()
        let records: [FuzzyTrackRecord] = [
            FuzzyTrackRecord(
                id: morningLightID,
                title: "Morning Light",
                artist: "SonoKeep Studio Ensemble",
                album: "Quiet Harbor",
                albumArtist: "SonoKeep Studio Ensemble",
                lyricsText: """
                [ti:Morning Light]
                [00:00.20]First light settles across the still water
                [00:01.70]Warm wooden tones carry through the room
                [00:03.30]Four slow chords open the quiet harbor
                [00:04.80]Hold the note as the next movement begins
                """
            ),
            FuzzyTrackRecord(
                id: harborNightID,
                title: "Harbor Night",
                artist: "SonoKeep Studio Ensemble",
                album: "Quiet Harbor",
                albumArtist: "SonoKeep Studio Ensemble",
                lyricsText: "[00:00.20]Lanterns fade across the midnight bay"
            )
        ]

        let index = FuzzyLibrarySearchIndex(tracks: records)
        for query in ["harbr nite", "harbor nite", "harbr night"] {
            let results = index.search(query: query, limitPerCategory: 10)
            XCTAssertEqual(
                results.songs.first?.trackID,
                harborNightID,
                "Query '\(query)' should rank 'Harbor Night' first in songs"
            )
            XCTAssertFalse(results.songs.contains { $0.trackID == morningLightID })
            if let lyricHit = results.lyricsMatches.first(where: { $0.trackID == morningLightID }),
               let snippet = lyricHit.matchedLyricSnippet {
                XCTAssertFalse(
                    snippet.localizedCaseInsensitiveContains("First light settles"),
                    "Lyric snippet for '\(query)' should highlight a matching line, not unrelated line 1"
                )
            }
        }
    }

    // MARK: - Wave M1 Regression Tests (C3, Surgical Delta Patch, Negative Artwork Cache)

    func testWaveM1FunctionalCustomisationNeverRequiresStudioPass() {
        var settings = MobileStudioSettings()
        settings.metadataTemplate = StudioTransportMetadataTemplate.forPreset(.audiophile)
        settings.iPadThumbnailFacets = true
        settings.iPadThumbnailSize = .large
        settings.showAlphabetIndex = false
        settings.badges.dr = true
        settings.badges.rating = true

        XCTAssertFalse(settings.requiresPass, "Functional layout, metadata, badges, and iPad facet choices must remain 100% free")
        XCTAssertEqual(settings.free.metadataTemplate, StudioTransportMetadataTemplate.forPreset(.audiophile))
        XCTAssertTrue(settings.free.iPadThumbnailFacets)
        XCTAssertEqual(settings.free.iPadThumbnailSize, .large)
        XCTAssertFalse(settings.free.showAlphabetIndex)

        // Paid cosmetic skin still gates cleanly while keeping functional choices intact.
        settings.look.skin = .vinyl
        XCTAssertTrue(settings.requiresPass)
        XCTAssertEqual(settings.free.look.skin, .studio)
        XCTAssertEqual(settings.free.metadataTemplate, StudioTransportMetadataTemplate.forPreset(.audiophile))
        XCTAssertTrue(settings.free.iPadThumbnailFacets)
    }

    @MainActor
    func testWaveM1SurgicalTrackMetadataDeltaUpdatesInPlaceWithoutFullReload() async throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let db = try LibraryDatabase(inMemory: true)
        let defaults = makeIsolatedDefaults()

        let source = LibrarySource(name: "Delta Source", rootPath: dir.path)
        try await db.upsertSource(source)

        let trackID = UUID()
        let track = Track(
            id: trackID,
            sourceID: source.id,
            filePath: dir.appendingPathComponent("01.flac").path,
            durationSeconds: 180,
            title: "Delta Song",
            artists: ["Delta Artist"],
            album: "Delta Album",
            albumArtists: ["Delta Artist"],
            rating: 0,
            playCount: 2,
            isLoved: false
        )
        try await db.upsertTrack(track)

        let store = MobileLibraryStore(database: db, userDefaults: defaults)
        await store.reload()
        XCTAssertEqual(store.tracks.count, 1)
        XCTAssertEqual(store.lovedTracks().count, 0)

        var updated = track
        updated.isLoved = true
        updated.rating = 5
        updated.playCount = 3
        try await db.upsertTrack(updated)

        NotificationCenter.default.post(
            name: .sonoKeepMobileTrackMetadataDidChange,
            object: nil,
            userInfo: [
                MobileTrackDeltaUserInfoKey.trackID: trackID,
                MobileTrackDeltaUserInfoKey.isLoved: true,
                MobileTrackDeltaUserInfoKey.rating: 5,
                MobileTrackDeltaUserInfoKey.playCount: 3
            ]
        )

        // Allow MainActor notification task to settle deterministically.
        let deltaApplied = await eventually {
            store.tracks.first?.isLoved == true
        }
        XCTAssertTrue(deltaApplied, "Timed out waiting for surgical track metadata delta to apply")

        XCTAssertEqual(store.tracks.first?.isLoved, true)
        XCTAssertEqual(store.tracks.first?.rating, 5)
        XCTAssertEqual(store.tracks.first?.playCount, 3)
        XCTAssertEqual(store.lovedTracks().map(\.id), [trackID])
        XCTAssertEqual(store.mostPlayedTracks().first?.playCount, 3)
    }

    func testWaveM1ArtworkCacheNegativeMissAndScopedInvalidation() async throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let cache = MobileArtworkCache(cacheDirectory: dir, maxDiskBytes: 8 * 1024 * 1024)
        let missingHash = "deadbeef-missing-\(UUID().uuidString)"

        // First miss records hash in negative cache.
        let first = await cache.loadImage(artworkHash: missingHash, maxPixelSize: 160)
        XCTAssertNil(first)

        // Storing valid artwork clears the negative miss entry and serves the image.
        let png = try makeSyntheticPNG(width: 64, height: 64, r: 40, g: 120, b: 200)
        _ = cache.storeArtworkData(png, hash: missingHash)
        let second = await cache.loadImage(artworkHash: missingHash, maxPixelSize: 160)
        XCTAssertNotNil(second)

        // Scoped invalidation clears only the target hash, not siblings.
        let siblingHash = "sibling-\(UUID().uuidString)"
        _ = cache.storeArtworkData(png, hash: siblingHash)
        cache.invalidate(hash: missingHash)
        let siblingAfter = await cache.loadImage(artworkHash: siblingHash, maxPixelSize: 160)
        XCTAssertNotNil(siblingAfter)
    }

    // MARK: - Wave M3 Tests (Marvis Home Builder, Ordered Playlist Insertion, OpenSubsonic & Radio Stores)

    @MainActor
    func testWaveM3MarvisHomeSectionRulesPresetsAndOrderedPlaylistInsertion() async throws {
        // 1. All 14 built-in Home section kinds must have valid UIKit SF Symbols.
        for kind in HomeSectionKind.allBuiltInKinds {
            XCTAssertNotNil(UIImage(systemName: kind.systemImage), "Invalid SF Symbol '\(kind.systemImage)' for \(kind.id)")
        }
        for preset in HomeLayoutPreset.allCases {
            XCTAssertFalse(HomeSectionConfig.preset(preset).visibleSections.isEmpty)
        }

        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let db = try LibraryDatabase(inMemory: true)
        let source = LibrarySource(name: "WaveM3", rootPath: dir.path)
        try await db.upsertSource(source)

        let hiRes = Track(
            id: UUID(), sourceID: source.id, filePath: dir.appendingPathComponent("hires.flac").path,
            format: .flac, sampleRate: 96_000, bitDepth: 24, durationSeconds: 200, isLossless: true, isHiRes: true,
            title: "HiRes Master", artists: ["Studio Trio"], album: "Studio Master", albumArtists: ["Studio Trio"],
            playCount: 0, isLoved: true
        )
        let mp3 = Track(
            id: UUID(), sourceID: source.id, filePath: dir.appendingPathComponent("mp3.mp3").path,
            format: .mp3, sampleRate: 44_100, bitDepth: 0, durationSeconds: 180, isLossless: false, isHiRes: false,
            title: "Compressed Cut", artists: ["Pop Duo"], album: "Radio Hits", albumArtists: ["Pop Duo"],
            playCount: 10, lastPlayed: Date(), isLoved: false
        )
        let oldFav = Track(
            id: UUID(), sourceID: source.id, filePath: dir.appendingPathComponent("old.flac").path,
            format: .flac, sampleRate: 44_100, bitDepth: 16, durationSeconds: 240, isLossless: true, isHiRes: false,
            title: "Forgotten Gem", artists: ["Archive Band"], album: "Deep Cuts", albumArtists: ["Archive Band"],
            playCount: 5, lastPlayed: Date().addingTimeInterval(-120 * 86_400), isLoved: true
        )
        try await db.upsertTracks([hiRes, mp3, oldFav])

        let store = MobileLibraryStore(database: db, userDefaults: makeIsolatedDefaults())
        await store.reload()

        let hiResShelf = HomeSectionItem(kind: .hiResAudio, rule: HomeSectionFilterRule(limit: 10, hiResOnly: true))
        XCTAssertEqual(store.tracks(forSection: hiResShelf).map(\.id), [hiRes.id])

        let rediscoverShelf = HomeSectionItem(kind: .rediscover, rule: HomeSectionFilterRule(limit: 10, excludePlayedWithinDays: 60))
        XCTAssertEqual(store.tracks(forSection: rediscoverShelf).map(\.id), [oldFav.id])

        let unplayedShelf = HomeSectionItem(kind: .unplayedAlbums)
        XCTAssertEqual(store.albums(forSection: unplayedShelf).map(\.title), ["Studio Master"])

        // 2. Ordered playlist insertion (M16): bottom, then top, then atIndex(1)
        let playlist = try await store.createManualPlaylist(name: "Ordered Mix", trackIDs: [mp3.id])
        try await store.addTracks([hiRes.id], toManualPlaylist: playlist.id, at: .top)
        try await store.addTracks([oldFav.id], toManualPlaylist: playlist.id, at: .atIndex(1))
        let updated = try XCTUnwrap(store.manualPlaylist(by: playlist.id))
        XCTAssertEqual(updated.trackIDs, [hiRes.id, oldFav.id, mp3.id])
    }

    @MainActor
    func testWaveM3OpenSubsonicAndRadioStoresZeroNetworkCRUD() async throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }

        // OpenSubsonic profile CRUD & offline track mapping (zero network calls)
        let subsonic = MobileOpenSubsonicStore(
            userDefaults: makeIsolatedDefaults(),
            cacheDirectory: dir.appendingPathComponent("subsonic-cache", isDirectory: true)
        )
        XCTAssertTrue(subsonic.profiles.isEmpty)
        let profile = try subsonic.addOrUpdateProfile(
            name: "Home Navidrome",
            serverURL: "https://music.example.local:4533",
            username: "listener",
            password: "secret",
            maxOfflineCacheMB: 1024
        )
        XCTAssertEqual(subsonic.profiles.count, 1)
        XCTAssertEqual(subsonic.activeProfile?.id, profile.id)
        let sampleSongJSON = """
        {
            "id": "song-42",
            "title": "Blue in Green",
            "album": "Kind of Blue",
            "artist": "Miles Davis",
            "track": 3,
            "discNumber": 1,
            "year": 1959,
            "genre": "Jazz",
            "duration": 327,
            "bitRate": 900,
            "bitDepth": 24,
            "samplingRate": 96000,
            "suffix": "flac"
        }
        """
        let sampleSong = try JSONDecoder().decode(OpenSubsonicSong.self, from: Data(sampleSongJSON.utf8))
        let localTrack = subsonic.makeTrack(from: sampleSong, localURL: dir.appendingPathComponent("song-42.flac"))
        XCTAssertEqual(localTrack.format, .flac)
        XCTAssertTrue(localTrack.isHiRes)
        subsonic.deleteProfile(profile.id)
        XCTAssertTrue(subsonic.profiles.isEmpty)

        // Radio store curated defaults + custom station + M3U import + discovery bookmark
        let radio = MobileRadioStore(userDefaults: makeIsolatedDefaults())
        XCTAssertFalse(radio.stations.isEmpty)
        XCTAssertFalse(radio.isPlaying)
        XCTAssertTrue(radio.addCustomStation(name: "Studio Jazz FLAC", streamURL: "https://jazz.example.local/stream.flac", genre: "Jazz"))
        XCTAssertEqual(radio.stations.first?.codecBadge, "FLAC")
        let importedCount = radio.importPlaylistText("#EXTM3U\n#EXTINF:-1,Ambient One\nhttps://ambient.example.local/live.mp3\n")
        XCTAssertEqual(importedCount, 1)
    }
}

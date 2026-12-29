import XCTest
import SonoKeepTestSupport
import SQLite3
@testable import SonoKeepCore

final class LibraryDatabaseTests: XCTestCase {

    private func tempDirURL() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("SonoKeepDBTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    func testLibraryFromANewerVersionIsLeftAlone() async throws {
        let root = try tempDirURL()
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("library.sqlite")
        let db = try LibraryDatabase(url: url)
        try await db.upsertTrack(Track(filePath: "/Music/1.flac", format: .flac, title: "One"))
        await db.close()

        var handle: OpaquePointer?
        XCTAssertEqual(sqlite3_open(url.path, &handle), SQLITE_OK)
        XCTAssertEqual(sqlite3_exec(handle, "INSERT INTO schema_version(version, applied_at) VALUES (99, 0);", nil, nil, nil), SQLITE_OK)
        sqlite3_close(handle)

        XCTAssertThrowsError(try LibraryDatabase(url: url)) { error in
            XCTAssertTrue(error.localizedDescription.contains("newer version of SonoKeep"), error.localizedDescription)
        }
    }

    func testScanManifestPointsOutSongsThatWereNotReadRight() async throws {
        let db = try LibraryDatabase.inMemory()
        let source = LibrarySource(name: "Music", rootPath: "/Music")
        try await db.upsertSource(source)
        func song(_ name: String, title: String, artists: [String] = ["Artist"], album: String = "Album", seconds: Double = 200) -> Track {
            Track(sourceID: source.id, filePath: "/Music/\(name)", format: .mp3, durationSeconds: seconds, title: title, artists: artists, album: album)
        }
        try await db.upsertTracks([
            song("good.mp3", title: "Björk", artists: ["Sigur Rós"]),
            song("chinese.mp3", title: "周杰伦"),
            song("garbled.mp3", title: "Plain", artists: ["ÖÜ½ÜÂ×"], album: "Name"),
            song("short.m4a", title: "Plain", seconds: 0)
        ])
        let manifest = try await db.fetchScanManifest(sourceID: source.id)
        func entry(_ name: String) throws -> TrackScanFingerprint { try XCTUnwrap(manifest["/Music/\(name)"]?.first) }
        XCTAssertEqual(try entry("good.mp3").unusualText, [])
        XCTAssertEqual(try entry("chinese.mp3").unusualText, [])
        XCTAssertEqual(try entry("garbled.mp3").unusualText, ["Plain", "Name", "ÖÜ½ÜÂ×"])
        XCTAssertEqual(manifest.values.joined().filter(\.hasNoLength).map(\.filePath), ["/Music/short.m4a"])
    }

    func testFileStampsKeepTheLibrarySizeRight() async throws {
        let db = try LibraryDatabase.inMemory()
        let a = Track(filePath: "/Music/1.flac", fileSize: 1_000, format: .flac)
        let b = Track(filePath: "/Music/2.flac", fileSize: 2_000, format: .flac)
        try await db.upsertTracks([a, b])
        let modified = Date(timeIntervalSince1970: 1_700_000_000)

        try await db.updateFileStamps([a.id: (1_500, modified), UUID(): (9_999, modified)])

        let row = try await db.fetchTrack(id: a.id)
        XCTAssertEqual(row?.fileSize, 1_500)
        XCTAssertEqual(row?.dateModified, modified)
        let stats = try await db.fetchLibraryStats()
        XCTAssertEqual(stats.totalBytes, 3_500)
    }

    func testOldBitPerfectClaimsAreNotRepeated() async throws {
        let db = try LibraryDatabase.inMemory()
        func session(_ key: String, _ summary: String) -> AlbumSessionRecord {
            let start = Date(timeIntervalSince1970: 1_700_000_000)
            return AlbumSessionRecord(
                albumKey: key, startedAt: start, endedAt: start.addingTimeInterval(60),
                tracksHeard: 1, tracksTotal: 1, heardInFull: true, signalPathSummary: summary
            )
        }
        try await db.insertAlbumSession(session("old", "MP3 16/44 → Hugo 2 · bit-perfect"))
        try await db.insertAlbumSession(session("new", "FLAC 24/96 → Hugo 2 \(AlbumSessionRecord.bitPerfectSuffix)"))
        let old = try await db.fetchAlbumSessions(albumKey: "old")
        let new = try await db.fetchAlbumSessions(albumKey: "new")
        let byKey = Dictionary(uniqueKeysWithValues: (old + new).map { ($0.albumKey, $0.signalPathSummary) })
        XCTAssertEqual(byKey["old"], "MP3 16/44 → Hugo 2")
        XCTAssertEqual(byKey["new"], "FLAC 24/96 → Hugo 2 · bit-perfect throughout")
    }

    func testMobileRemovalPreservesSharedAudioUntilLastCueIsRemoved() async throws {
        let root = try tempDirURL()
        defer { try? FileManager.default.removeItem(at: root) }
        let shared = root.appendingPathComponent("Concert.flac")
        try Data([1, 2, 3]).write(to: shared)
        let db = try LibraryDatabase.inMemory()
        let a = Track(filePath: shared.path, format: .flac, cueTrackNumber: 1)
        let b = Track(filePath: shared.path, format: .flac, cueTrackNumber: 2)
        try await db.upsertTracks([a, b])

        let first = try await db.deleteMobileTracks(ids: [a.id, a.id], managedDirectory: root)
        XCTAssertEqual(first, 0)
        XCTAssertEqual(try Data(contentsOf: shared), Data([1, 2, 3]))
        let stillPresent = try await db.fetchTracks(filePath: shared.path)
        XCTAssertEqual(stillPresent.map(\.id), [b.id])

        let second = try await db.deleteMobileTracks(ids: [b.id], managedDirectory: root)
        XCTAssertEqual(second, 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: shared.path))
    }

    /// The words beside a removed song stayed, and the next song with that file name showed them.
    func testMobileRemovalTakesTheLyricsFileAlongUnlessAnotherFormatOfTheSongStays() async throws {
        let fm = FileManager.default
        let root = try tempDirURL()
        defer { try? fm.removeItem(at: root) }
        for name in ["Alone.flac", "Alone.lrc", "Both.flac", "Both.MP3", "Both.lrc", "Other.lrc"] {
            try Data([1]).write(to: root.appendingPathComponent(name))
        }
        func left() throws -> [String] { try fm.contentsOfDirectory(atPath: root.path).sorted() }
        let db = try LibraryDatabase.inMemory()
        let alone = Track(filePath: root.appendingPathComponent("Alone.flac").path, format: .flac)
        let both = Track(filePath: root.appendingPathComponent("Both.flac").path, format: .flac)
        let last = Track(filePath: root.appendingPathComponent("Both.MP3").path, format: .mp3)
        try await db.upsertTracks([alone, both, last])

        _ = try await db.deleteMobileTracks(ids: [alone.id, both.id], managedDirectory: root)
        XCTAssertEqual(try left(), ["Both.MP3", "Both.lrc", "Other.lrc"])
        _ = try await db.deleteMobileTracks(ids: [last.id], managedDirectory: root)
        XCTAssertEqual(try left(), ["Other.lrc"])
    }

    func testMobileRemovalProtectsSiblingFoldersDirectoriesAndLinks() async throws {
        let fm = FileManager.default
        let container = try tempDirURL()
        defer { try? fm.removeItem(at: container) }
        let root = container.appendingPathComponent("Music", isDirectory: true)
        let inside = root.appendingPathComponent("Album", isDirectory: true)
        let sibling = container.appendingPathComponent("MusicBackup", isDirectory: true)
        for dir in [inside, sibling] { try fm.createDirectory(at: dir, withIntermediateDirectories: true) }
        let keep = inside.appendingPathComponent("Keep.flac")
        let original = sibling.appendingPathComponent("Original.flac")
        for file in [keep, original] { try Data([7]).write(to: file) }
        let fileLink = root.appendingPathComponent("Link.flac")
        let dirLink = root.appendingPathComponent("Folder")
        try fm.createSymbolicLink(at: fileLink, withDestinationURL: original)
        try fm.createSymbolicLink(at: dirLink, withDestinationURL: sibling)
        let db = try LibraryDatabase.inMemory()
        let protected = [root, inside, original, fileLink, dirLink.appendingPathComponent("Original.flac")]
            .map { Track(filePath: $0.path, format: .flac) }
        try await db.upsertTracks(protected)
        let failed = try await db.deleteMobileTracks(ids: protected.map(\.id), managedDirectory: root)
        XCTAssertEqual(failed, 0)
        for url in [root, inside, keep, original, fileLink, dirLink] {
            XCTAssertTrue(fm.fileExists(atPath: url.path), url.lastPathComponent)
        }
        let local = Track(filePath: keep.path, format: .flac)
        try await db.upsertTrack(local)
        _ = try await db.deleteMobileTracks(ids: [local.id], managedDirectory: nil)
        XCTAssertTrue(fm.fileExists(atPath: keep.path))
    }

    func testDelayedSourceEditsPreserveReconnectAndCannotRestoreRemovedFolder() async throws {
        let db = try LibraryDatabase.inMemory()
        var draft = LibrarySource(name: "Records", rootPath: "/Volumes/Old", bookmarkData: Data([1]))
        try await db.upsertSource(draft)

        var current = draft
        current.rootPath = "/Volumes/Reconnected"
        current.bookmarkData = Data([2, 3])
        current.isOnline = false
        current.lastScanDate = Date(timeIntervalSince1970: 1770000000)
        try await db.upsertSource(current)

        draft.filter.includePatterns = ["*.flac"]
        draft.watchEnabled = false
        let saved = try await db.saveSourceSettings(draft)
        current.filter = draft.filter
        current.watchEnabled = false
        XCTAssertEqual(saved, current)
        let persisted = try await db.fetchSource(id: draft.id)
        XCTAssertEqual(persisted, current)

        try await db.deleteSource(id: draft.id)
        let vanished = try await db.saveSourceSettings(draft)
        let stillGone = try await db.fetchSource(id: draft.id)
        XCTAssertNil(vanished)
        XCTAssertNil(stillGone)
    }

    func testFolderCountsIncludeOfflineFilesAndExcludeUnassignedTracks() async throws {
        let db = try LibraryDatabase.inMemory()
        let a = LibrarySource(name: "Records", rootPath: "/Records")
        let b = LibrarySource(name: "Archive", rootPath: "/Archive")
        try await db.upsertSource(a)
        try await db.upsertSource(b)
        try await db.upsertTracks([
            Track(sourceID: a.id, filePath: "/Records/1.flac", format: .flac),
            Track(sourceID: a.id, filePath: "/Records/2.flac", isOffline: true, format: .flac),
            Track(sourceID: b.id, filePath: "/Archive/1.flac", isOffline: true, format: .flac),
            Track(filePath: "/Elsewhere/1.flac", format: .flac)
        ])
        let counts = try await db.fetchTrackCountsBySource()
        XCTAssertEqual(counts, [a.id: 2, b.id: 1])
    }

    func testFullEntityCRUDAndTrackRoundTrip() async throws {
        let db = try LibraryDatabase.inMemory()

        // Built-ins seeded automatically
        let seededTags = try await db.fetchVirtualTags()
        XCTAssertEqual(seededTags.count, VirtualTagDefinition.builtIns.count)
        let seededLayouts = try await db.fetchSavedLayouts()
        XCTAssertEqual(seededLayouts.count, SavedLayout.builtIns.count)

        // Source CRUD
        let source = LibrarySource(
            name: "NAS Hi-Res",
            rootPath: "/Volumes/NAS/Music",
            volumeUUID: "VOL-1234",
            volumeName: "NAS",
            isExternal: true,
            isNetwork: true,
            isOnline: true,
            managementMode: .nonDestructive,
            isInbox: true
        )
        try await db.upsertSource(source)
        let fetchedSource = try await db.fetchSource(id: source.id)
        XCTAssertEqual(fetchedSource?.name, "NAS Hi-Res")
        XCTAssertEqual(fetchedSource?.volumeUUID, "VOL-1234")
        XCTAssertEqual(fetchedSource?.isInbox, true)

        // Rich Track full round-trip (multi-value, custom fields, waveform, classical, CUE, ReplayGain, lyrics)
        let track = Track(
            sourceID: source.id,
            filePath: "/Volumes/NAS/Music/Classical/Beethoven/Sym9.flac",
            volumeUUID: "VOL-1234",
            relativePath: "Classical/Beethoven/Sym9.flac",
            isOffline: false,
            fileSize: 120_000_000,
            fileHash: "sha256-abcdef",
            audioFingerprint: "fp-xyz",
            dateAdded: Date(timeIntervalSince1970: 1_700_000_000),
            dateModified: Date(timeIntervalSince1970: 1_700_000_500),
            format: .flac,
            tagTypes: [.vorbis],
            codecName: "FLAC",
            sampleRate: 96000,
            bitDepth: 24,
            channels: 2,
            bitrateKbps: 2850,
            durationSeconds: 924.5,
            isLossless: true,
            isHiRes: true,
            cueSheetPath: "/Volumes/NAS/Music/Classical/Beethoven/Sym9.cue",
            cueTrackNumber: 1,
            cueStartSeconds: 0.0,
            cueEndSeconds: 924.5,
            replayGainTrackDb: -4.25,
            replayGainTrackPeak: 0.9123,
            replayGainAlbumDb: -3.8,
            replayGainAlbumPeak: 0.951,
            dynamicRangeDR: 14,
            peakToLoudnessRatio: 15.75,
            waveformPeaks: [0.1, 0.5, 0.95, 0.3],
            artworkHash: "art-hash-01",
            artworkWidth: 1400,
            artworkHeight: 1400,
            hasFrontCover: true,
            hasBackCover: true,
            hasBooklet: true,
            lyricsPlain: "Freude, schöner Götterfunken",
            lyricsSyncedLRC: "[00:10.50]Freude, schöner Götterfunken",
            title: "Symphony No. 9: I. Allegro",
            artists: ["Berliner Philharmoniker", "Herbert von Karajan"],
            album: "Beethoven: 9 Symphonien",
            albumArtists: ["Herbert von Karajan"],
            genres: ["Classical", "Symphony"],
            trackNumber: 1,
            trackTotal: 4,
            discNumber: 1,
            discTotal: 5,
            year: 1963,
            originalYear: 1824,
            releaseDate: "1963-10-01",
            comment: "Legendary 1963 cycle, \"Jesus-Christus-Kirche\"\nBerlin",
            grouping: "Orchestral",
            copyright: "DG",
            isrc: "DEF056300010",
            barcode: "0028947771579",
            catalogNumber: "477 7157",
            recordLabel: "Deutsche Grammophon",
            bpm: 88,
            musicalKey: "Dm",
            isCompilation: false,
            isGapless: true,
            sortTitle: "Symphony No. 09: I. Allegro",
            sortArtist: "Karajan, Herbert von",
            sortAlbum: "Beethoven: 09 Symphonien",
            sortAlbumArtist: "Karajan, Herbert von",
            sortComposer: "Beethoven, Ludwig van",
            composers: ["Ludwig van Beethoven"],
            work: "Symphony No. 9 in D minor, Op. 125",
            movement: "I. Allegro ma non troppo",
            movementNumber: 1,
            movementTotal: 4,
            conductors: ["Herbert von Karajan"],
            performers: ["Berliner Philharmoniker"],
            orchestra: "Berliner Philharmoniker",
            moods: ["Heroic", "Dramatic"],
            styles: ["Romantic"],
            customFields: ["PRESSING": ["First German Tulip"], "MIC": ["Neumann U47"]],
            musicBrainzTrackID: "mb-t1",
            musicBrainzRecordingID: "mb-r1",
            musicBrainzReleaseID: "mb-rel1",
            musicBrainzArtistID: "mb-a1",
            discogsReleaseID: "dg-123",
            rating: 100,
            playCount: 5,
            skipCount: 0,
            lastPlayed: Date(timeIntervalSince1970: 1_710_000_000),
            isLoved: true
        )

        try await db.upsertTrack(track)
        let loaded = try await db.fetchTrack(id: track.id)
        XCTAssertEqual(loaded, track)

        let byPath = try await db.fetchTrack(filePath: track.filePath)
        XCTAssertEqual(byPath?.id, track.id)

        // Multi-value index verification
        let indexedGenres = try await db.fetchIndexedMultiValues(field: "genre")
        XCTAssertEqual(indexedGenres, ["Classical", "Symphony"])
        let indexedArtists = try await db.fetchIndexedMultiValues(field: "artist")
        XCTAssertEqual(indexedArtists, ["Berliner Philharmoniker", "Herbert von Karajan"])

        // Play recording + rating updates + sync log hooks
        try await db.recordPlay(trackID: track.id, completed: true, durationPlayed: 924.5)
        try await db.recordPlay(trackID: track.id, completed: false, durationPlayed: 15.0)
        try await db.setRating(trackID: track.id, rating: 80)

        let afterStats = try await db.fetchTrack(id: track.id)!
        XCTAssertEqual(afterStats.playCount, 6)
        XCTAssertEqual(afterStats.skipCount, 1)
        XCTAssertEqual(afterStats.rating, 80)

        let history = try await db.fetchPlayHistory(limit: 10)
        XCTAssertEqual(history.count, 2)

        let statChanges = try await db.fetchPlayStatChanges()
        XCTAssertEqual(statChanges.count, 3)
        XCTAssertEqual(statChanges.map(\.playCountDelta), [1, 0, 0])
        XCTAssertEqual(statChanges.map(\.skipCountDelta), [0, 1, 0])
        XCTAssertEqual(statChanges.last?.rating, 80)

        // Playlist folders, manual playlists, smart playlists
        let folder = PlaylistFolder(name: "Audiophile")
        try await db.upsertPlaylistFolder(folder)
        let folders = try await db.fetchPlaylistFolders()
        XCTAssertEqual(folders.count, 1)

        let manual = ManualPlaylist(name: "Reference Demos", folderID: folder.id, trackIDs: [track.id])
        try await db.upsertManualPlaylist(manual)
        let fetchedManual = try await db.fetchManualPlaylist(id: manual.id)
        XCTAssertEqual(fetchedManual?.trackIDs, [track.id])

        let smart = SmartPlaylist(name: "Hi-Res Only", folderID: folder.id, rootGroup: SmartRuleGroup(children: [
            .predicate(SmartRulePredicate(field: .isHiRes, op: .isTrue))
        ]))
        try await db.upsertSmartPlaylist(smart)
        let fetchedSmart = try await db.fetchSmartPlaylist(id: smart.id)
        XCTAssertEqual(fetchedSmart?.name, "Hi-Res Only")

        // Virtual tag CRUD
        let customVTag = VirtualTagDefinition(key: "label_upper", displayName: "Label Upper", expression: "upper(record_label)")
        try await db.upsertVirtualTag(customVTag)
        let allVTags = try await db.fetchVirtualTags()
        XCTAssertTrue(allVTags.contains(where: { $0.key == "label_upper" }))

        // Tag edit transactions & snapshots
        let txID = UUID()
        let snap = TagSnapshot(transactionID: txID, trackID: track.id, filePath: track.filePath, operationName: "Case Fix", previousTrack: track)
        let tx = TagEditTransaction(id: txID, operationName: "Case Fix", snapshots: [snap])
        try await db.saveTagTransaction(tx)
        let loadedTx = try await db.fetchTagTransaction(id: txID)
        XCTAssertEqual(loadedTx?.snapshots.count, 1)
        XCTAssertFalse(loadedTx?.isRestored ?? true)
        try await db.markTagTransactionRestored(id: txID)
        let restoredTx = try await db.fetchTagTransaction(id: txID)
        XCTAssertTrue(restoredTx?.isRestored ?? false)

        // Scrobble queue
        let scrobble = ScrobbleQueueItem(service: .listenBrainz, trackID: track.id, artist: "Beethoven", title: "Sym 9", durationSeconds: 924)
        try await db.enqueueScrobble(scrobble)
        let lbQueue = try await db.fetchScrobbleQueue(service: .listenBrainz)
        XCTAssertEqual(lbQueue.count, 1)
        try await db.deleteScrobbleItem(id: scrobble.id)
        let emptyQueue = try await db.fetchScrobbleQueue()
        XCTAssertTrue(emptyQueue.isEmpty)

        // Artwork cache
        let artBytes = Data([0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10])
        try await db.saveArtwork(hash: "art-hash-01", mimeType: "image/jpeg", width: 1400, height: 1400, data: artBytes)
        let fetchedArt = try await db.fetchArtwork(hash: "art-hash-01")
        XCTAssertEqual(fetchedArt?.data, artBytes)
        let artCacheSize = try await db.artworkCacheSizeBytes()
        XCTAssertEqual(artCacheSize, Int64(artBytes.count))

        // Preferences
        var prefs = AppPreferences()
        prefs.hasCompletedOnboarding = true
        prefs.tagWritePolicy = .canWriteTags
        prefs.crossfadeSeconds = 3.5
        try await db.savePreferences(prefs)
        let fetchedPrefs = try await db.fetchPreferences()
        XCTAssertEqual(fetchedPrefs, prefs)
    }

    func testNonLatinCollationAggregationsAndOfflineToggling() async throws {
        let db = try LibraryDatabase.inMemory()

        let src = LibrarySource(name: "External SSD", rootPath: "/Volumes/SSD/Music", isExternal: true, isOnline: true)
        try await db.upsertSource(src)

        let tracks = [
            Track(sourceID: src.id, filePath: "/Volumes/SSD/Music/Classical/02.flac", format: .flac, sampleRate: 96000, bitDepth: 24, durationSeconds: 300, isLossless: true, title: "Symphony No. 10", artists: ["Оркестр"], album: "Симфонии", genres: ["Classical"], trackNumber: 2, year: 1975, composers: ["Дмитрий Шостакович"], work: "Symphony No. 10", movement: "II. Allegro", movementNumber: 2, conductors: ["Евгений Мравинский"]),
            Track(sourceID: src.id, filePath: "/Volumes/SSD/Music/Classical/01.flac", format: .flac, sampleRate: 96000, bitDepth: 24, durationSeconds: 400, isLossless: true, title: "Symphony No. 2", artists: ["Оркестр"], album: "Симфонии", genres: ["Classical"], trackNumber: 1, year: 1975, composers: ["Дмитрий Шостакович"], work: "Symphony No. 10", movement: "I. Moderato", movementNumber: 1, conductors: ["Евгений Мравинский"]),
            Track(sourceID: src.id, filePath: "/Volumes/SSD/Music/JP/01.flac", format: .flac, sampleRate: 44100, bitDepth: 16, durationSeconds: 240, isLossless: true, title: "かきくけこ", artists: ["坂本龍一"], album: "音楽", genres: ["Ambient", "Electronic"], year: 1983),
            Track(sourceID: src.id, filePath: "/Volumes/SSD/Music/JP/02.flac", format: .flac, sampleRate: 44100, bitDepth: 16, durationSeconds: 210, isLossless: true, title: "あいうえお", artists: ["坂本龍一"], album: "音楽", genres: ["Ambient"], year: 1983),
            Track(sourceID: src.id, filePath: "/Volumes/SSD/Music/EU/01.mp3", format: .mp3, sampleRate: 44100, bitDepth: 16, bitrateKbps: 320, durationSeconds: 180, isLossless: false, title: "Café", artists: ["Björk"], album: "Acoustic", genres: ["Art Pop"], year: 1997),
            Track(sourceID: src.id, filePath: "/Volumes/SSD/Music/EU/02.mp3", format: .mp3, sampleRate: 44100, bitDepth: 16, bitrateKbps: 320, durationSeconds: 190, isLossless: false, title: "Cage", artists: ["Björk"], album: "Acoustic", genres: ["Art Pop"], year: 1997)
        ]

        try await db.upsertTracks(tracks)

        // MAC_LOCALIZED SQL collation check: natural numbers ("No. 2" < "No. 10"), accented Latin ("Café" < "Cage"), Japanese ("あ..." < "か...")
        let sorted = try await db.fetchAllTracks(sort: TrackSortSpec(field: "title", ascending: true))
        let titles = sorted.map(\.title)
        XCTAssertTrue(titles.firstIndex(of: "Symphony No. 2")! < titles.firstIndex(of: "Symphony No. 10")!)
        XCTAssertTrue(titles.firstIndex(of: "Café")! < titles.firstIndex(of: "Cage")!)
        XCTAssertTrue(titles.firstIndex(of: "あいうえお")! < titles.firstIndex(of: "かきくけこ")!)

        // CJK & diacritic search via LibraryDatabase.searchTracks
        let jpHits = try await db.searchTracks(query: "坂本龍一")
        XCTAssertEqual(jpHits.count, 2)
        let cafeHits = try await db.searchTracks(query: "cafe")
        XCTAssertEqual(cafeHits.map(\.title), ["Café"])

        // Aggregations: stats, albums, classical works, folder tree, column browser
        let stats = try await db.fetchLibraryStats()
        XCTAssertEqual(stats.totalTracks, 6)
        XCTAssertEqual(stats.totalAlbums, 3)
        XCTAssertEqual(stats.hiResTrackCount, 2)
        XCTAssertEqual(stats.losslessTrackCount, 4)

        let albums = try await db.fetchAlbums()
        XCTAssertEqual(albums.count, 3)

        let works = try await db.fetchClassicalWorks()
        XCTAssertEqual(works.count, 1)
        XCTAssertEqual(works[0].movementCount, 2)

        let tree = try await db.buildFolderTree()
        XCTAssertEqual(tree.count, 1)
        XCTAssertEqual(tree[0].name, "External SSD")
        XCTAssertEqual(tree[0].trackCount, 6)
        XCTAssertEqual(tree[0].children.count, 3) // Classical, EU, JP

        let browserGenres = try await db.fetchColumnBrowserValues(field: .genre)
        XCTAssertEqual(browserGenres, ["Ambient", "Art Pop", "Classical", "Electronic"])
        let browserDecades = try await db.fetchColumnBrowserValues(field: .decade)
        XCTAssertEqual(browserDecades, ["1970s", "1980s", "1990s"])

        // Offline source toggle: marks all 6 tracks offline WITHOUT deleting a single track!
        try await db.markSourceOffline(sourceID: src.id, isOffline: true)
        let countOffline = try await db.fetchTrackCount()
        let statsOffline = try await db.fetchLibraryStats()
        let sourceOffline = try await db.fetchSource(id: src.id)!
        XCTAssertEqual(countOffline, 6)
        XCTAssertEqual(statsOffline.offlineTrackCount, 6)
        XCTAssertFalse(sourceOffline.isOnline)

        // Toggle back online
        try await db.markSourceOffline(sourceID: src.id, isOffline: false)
        let statsOnline = try await db.fetchLibraryStats()
        let sourceOnline = try await db.fetchSource(id: src.id)!
        XCTAssertEqual(statsOnline.offlineTrackCount, 0)
        XCTAssertTrue(sourceOnline.isOnline)
    }

    func testOnlineWALBackupIntegrityAndCSVJSONExport() async throws {
        let dir = try tempDirURL()
        defer { try? FileManager.default.removeItem(at: dir) }

        let dbURL = dir.appendingPathComponent("library.sqlite")
        let backupURL = dir.appendingPathComponent("backups/library-backup.sqlite")
        let jsonURL = dir.appendingPathComponent("export/tracks.json")
        let csvURL = dir.appendingPathComponent("export/tracks.csv")

        let db = try LibraryDatabase(url: dbURL)
        let t1 = Track(
            filePath: "/music/miles/so_what.flac",
            format: .flac,
            sampleRate: 96000,
            bitDepth: 24,
            durationSeconds: 562.5,
            isLossless: true,
            title: "So What, \"Live\"",
            artists: ["Miles Davis", "John Coltrane"],
            album: "Kind of Blue",
            genres: ["Jazz"],
            year: 1959,
            comment: "Line 1\nLine 2, with comma",
            customFields: ["edition": ["2013 Remaster"]],
            rating: 100
        )
        let t2 = Track(
            filePath: "/music/jp/merry.flac",
            format: .flac,
            sampleRate: 44100,
            bitDepth: 16,
            durationSeconds: 290,
            isLossless: true,
            title: "戦場のメリークリスマス",
            artists: ["坂本龍一"],
            album: "Merry Christmas Mr. Lawrence",
            genres: ["Soundtrack"],
            year: 1983,
            rating: 80
        )
        try await db.upsertTracks([t1, t2])

        // Integrity checks (quick + full)
        let quickOK = try await db.checkIntegrity(full: false)
        let fullOK = try await db.checkIntegrity(full: true)
        XCTAssertTrue(quickOK)
        XCTAssertTrue(fullOK)

        // Live online WAL backup while source DB is open!
        try await db.createBackup(to: backupURL)
        XCTAssertTrue(FileManager.default.fileExists(atPath: backupURL.path))

        // Open backup independently and verify all tracks & FTS5 search survive intact
        let restoredDB = try LibraryDatabase(url: backupURL)
        let backupIntegrity = try await restoredDB.checkIntegrity(full: true)
        let backupCount = try await restoredDB.fetchTrackCount()
        let searchBackup = try await restoredDB.searchTracks(query: "miles")
        XCTAssertTrue(backupIntegrity)
        XCTAssertEqual(backupCount, 2)
        XCTAssertEqual(searchBackup.map(\.id), [t1.id])
        await restoredDB.close()

        // JSON export & decode verification
        try await db.exportTracksToJSON(url: jsonURL)
        let jsonData = try Data(contentsOf: jsonURL)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let decodedTracks = try decoder.decode([Track].self, from: jsonData)
        XCTAssertEqual(decodedTracks.count, 2)
        XCTAssertTrue(decodedTracks.contains(where: { $0.id == t1.id }))

        // CSV export verification (UTF-8 BOM + RFC 4180 quote/newline escaping + Unicode)
        try await db.exportTracksToCSV(url: csvURL, includeUTF8BOM: true)
        let csvData = try Data(contentsOf: csvURL)
        XCTAssertEqual(Array(csvData.prefix(3)), [0xEF, 0xBB, 0xBF]) // UTF-8 BOM
        let csvText = String(data: csvData, encoding: .utf8)!
        XCTAssertTrue(csvText.contains("\"So What, \"\"Live\"\"\""))
        XCTAssertTrue(csvText.contains("\"Line 1\nLine 2, with comma\""))
        XCTAssertTrue(csvText.contains("戦場のメリークリスマス"))
        XCTAssertTrue(csvText.contains("Miles Davis; John Coltrane"))
        XCTAssertTrue(csvText.contains("2013 Remaster"))

        await db.close()
    }

    func testScaleBenchmark25000TracksInstantFTS5Search() async throws {
        let dir = try tempDirURL()
        defer { try? FileManager.default.removeItem(at: dir) }

        let dbURL = dir.appendingPathComponent("scale-benchmark.sqlite")
        let db = try LibraryDatabase(url: dbURL)

        let totalCount = 25_000
        let genres = ["Jazz", "Classical", "Rock", "Electronic", "Ambient", "Folk", "Soul", "Metal"]
        var batch: [Track] = []
        batch.reserveCapacity(totalCount)

        for i in 0..<totalCount {
            let albumIdx = i / 12
            let trackNum = (i % 12) + 1
            let isNeedle = (i == 17_420)
            let isHiResTrack = isNeedle || (i % 4 == 0)
            batch.append(Track(
                filePath: "/Volumes/Library/Album_\(albumIdx)/Track_\(trackNum)_\(i).flac",
                fileSize: 32_000_000,
                format: isHiResTrack ? .flac : .mp3,
                sampleRate: isHiResTrack ? 96000 : 44100,
                bitDepth: isHiResTrack ? 24 : 16,
                bitrateKbps: isHiResTrack ? 2600 : 320,
                durationSeconds: 245.0,
                isLossless: isHiResTrack,
                isHiRes: isHiResTrack,
                title: isNeedle ? "Nocturne in Quasar Minor" : "Composition Part \(trackNum) Op \(albumIdx)",
                artists: [isNeedle ? "Zephyrus Quartet" : "Ensemble \(albumIdx % 400)"],
                album: isNeedle ? "Celestial Echoes" : "Anthology Volume \(albumIdx)",
                albumArtists: [isNeedle ? "Zephyrus Quartet" : "Ensemble \(albumIdx % 400)"],
                genres: [genres[i % genres.count]],
                trackNumber: trackNum,
                discNumber: 1,
                year: 1955 + (albumIdx % 70),
                rating: (i % 5) * 20
            ))
        }

        let insertStart = CFAbsoluteTimeGetCurrent()
        try await db.upsertTracks(batch)
        let insertElapsedMs = (CFAbsoluteTimeGetCurrent() - insertStart) * 1000.0

        let storedCount = try await db.fetchTrackCount()
        XCTAssertEqual(storedCount, totalCount)

        // Measure FTS5 instant search latency across 25,000 tracks!
        let searchStart = CFAbsoluteTimeGetCurrent()
        let hits = try await db.searchTracks(query: "quasar zephyrus format:flac hires:true")
        let searchElapsedMs = (CFAbsoluteTimeGetCurrent() - searchStart) * 1000.0

        XCTAssertEqual(hits.count, 1)
        XCTAssertEqual(hits.first?.title, "Nocturne in Quasar Minor")
        XCTAssertLessThan(
            searchElapsedMs,
            timeLimit(50),
            "Expected FTS5 instant search across \(totalCount) tracks in <50ms, took \(String(format: "%.2f", searchElapsedMs))ms (bulk insert took \(String(format: "%.0f", insertElapsedMs))ms)"
        )

        // Also test phrase FTS5 query with limit
        let broadStart = CFAbsoluteTimeGetCurrent()
        let broadHits = try await db.searchTracks(query: "\"Anthology Volume 500\"", limit: 25)
        let broadElapsedMs = (CFAbsoluteTimeGetCurrent() - broadStart) * 1000.0
        XCTAssertEqual(broadHits.count, 12)
        XCTAssertLessThan(broadElapsedMs, timeLimit(50))
        print("[Benchmark 25k tracks] insert=\(String(format: "%.0f", insertElapsedMs))ms, needleFTS=\(String(format: "%.2f", searchElapsedMs))ms, phraseFTS=\(String(format: "%.2f", broadElapsedMs))ms")

        await db.close()
    }

    func testDynamicRangePLRSourceInboxTagActionGroupsAndExports() async throws {
        let dir = try tempDirURL()
        defer { try? FileManager.default.removeItem(at: dir) }

        let dbURL = dir.appendingPathComponent("pro-features.sqlite")
        let db = try LibraryDatabase(url: dbURL)

        // 1. LibrarySource.isInbox persistence & toggle
        var inboxSource = LibrarySource(name: "Downloads Inbox", rootPath: "/Users/me/Music/Inbox", isInbox: true)
        let mainSource = LibrarySource(name: "Main Library", rootPath: "/Users/me/Music/Library", isInbox: false)
        try await db.upsertSource(inboxSource)
        try await db.upsertSource(mainSource)

        let fetchedInbox1 = try await db.fetchSource(id: inboxSource.id)
        let fetchedMain = try await db.fetchSource(id: mainSource.id)
        XCTAssertEqual(fetchedInbox1?.isInbox, true)
        XCTAssertEqual(fetchedMain?.isInbox, false)

        inboxSource.isInbox = false
        try await db.upsertSource(inboxSource)
        let fetchedInbox2 = try await db.fetchSource(id: inboxSource.id)
        XCTAssertEqual(fetchedInbox2?.isInbox, false)

        // 2. Dynamic Range DR & PLR DB roundtrip + DB search + sorting + exports
        let audiophile = Track(
            sourceID: mainSource.id,
            filePath: "/Users/me/Music/Library/high_dr.flac",
            format: .flac,
            sampleRate: 96000,
            bitDepth: 24,
            isLossless: true,
            replayGainTrackDb: -5.2,
            dynamicRangeDR: 14,
            peakToLoudnessRatio: 15.4,
            title: "Dynamic Masterpiece",
            artists: ["Acoustic Trio"],
            album: "Open Air",
            genres: ["Jazz"]
        )
        let moderate = Track(
            sourceID: mainSource.id,
            filePath: "/Users/me/Music/Library/mid_dr.flac",
            format: .flac,
            sampleRate: 44100,
            bitDepth: 16,
            isLossless: true,
            replayGainAlbumDb: -7.1,
            dynamicRangeDR: 10,
            peakToLoudnessRatio: 11.2,
            title: "Balanced Studio Cut",
            artists: ["Indie Band"],
            album: "Equilibrium",
            genres: ["Indie"]
        )
        let compressed = Track(
            sourceID: mainSource.id,
            filePath: "/Users/me/Music/Library/low_dr.mp3",
            format: .mp3,
            bitrateKbps: 320,
            dynamicRangeDR: 5,
            peakToLoudnessRatio: 6.3,
            title: "Loudness War Single",
            artists: ["Pop Star"],
            album: "Brickwalled",
            genres: ["Pop"]
        )
        let unmeasured = Track(
            sourceID: mainSource.id,
            filePath: "/Users/me/Music/Library/unmeasured.mp3",
            format: .mp3,
            bitrateKbps: 256,
            dynamicRangeDR: nil,
            peakToLoudnessRatio: nil,
            title: "Unscanned Demo",
            artists: ["Garage Act"],
            album: "Tapes",
            genres: ["Rock"]
        )
        try await db.upsertTracks([audiophile, moderate, compressed, unmeasured])

        let fetchedAudio = try await db.fetchTrack(id: audiophile.id)
        XCTAssertEqual(fetchedAudio?.dynamicRangeDR, 14)
        XCTAssertEqual(fetchedAudio?.peakToLoudnessRatio, 15.4)
        let fetchedUnmeasured = try await db.fetchTrack(id: unmeasured.id)
        XCTAssertNil(fetchedUnmeasured?.dynamicRangeDR)
        XCTAssertNil(fetchedUnmeasured?.peakToLoudnessRatio)

        // DB search with dr: and has:replaygain
        let highDR = try await db.searchTracks(query: "dr:>=10")
        XCTAssertEqual(Set(highDR.map(\.id)), Set([audiophile.id, moderate.id]))
        let rangeDR = try await db.searchTracks(query: "dr:8..14")
        XCTAssertEqual(Set(rangeDR.map(\.id)), Set([audiophile.id, moderate.id]))
        let lowDR = try await db.searchTracks(query: "dr:<7")
        XCTAssertEqual(lowDR.map(\.id), [compressed.id])
        let withRG = try await db.searchTracks(query: "has:replaygain")
        XCTAssertEqual(Set(withRG.map(\.id)), Set([audiophile.id, moderate.id]))
        let withoutRG = try await db.searchTracks(query: "-has:replaygain")
        XCTAssertEqual(Set(withoutRG.map(\.id)), Set([compressed.id, unmeasured.id]))

        // Sort by dynamicRange descending
        let sortedByDR = try await db.fetchAllTracks(sort: TrackSortSpec(field: "dynamicRange", ascending: false))
        XCTAssertEqual(sortedByDR.map(\.id), [audiophile.id, moderate.id, compressed.id, unmeasured.id])

        // CSV & JSON export verification for DynamicRangeDR & PeakToLoudnessRatio
        let csvURL = dir.appendingPathComponent("dr-export.csv")
        let jsonURL = dir.appendingPathComponent("dr-export.json")
        try await db.exportTracksToCSV(url: csvURL)
        try await db.exportTracksToJSON(url: jsonURL)

        let csvText = try String(contentsOf: csvURL, encoding: .utf8)
        XCTAssertTrue(csvText.contains("DynamicRangeDR,PeakToLoudnessRatio"))
        XCTAssertTrue(csvText.contains(",14,15.40,"))
        XCTAssertTrue(csvText.contains(",10,11.20,"))
        XCTAssertTrue(csvText.contains(",5,6.30,"))

        let jsonDecoder = JSONDecoder()
        jsonDecoder.dateDecodingStrategy = .iso8601
        let decodedJSON = try jsonDecoder.decode([Track].self, from: Data(contentsOf: jsonURL))
        let jsonAudiophile = decodedJSON.first { $0.id == audiophile.id }
        XCTAssertEqual(jsonAudiophile?.dynamicRangeDR, 14)
        XCTAssertEqual(jsonAudiophile?.peakToLoudnessRatio, 15.4)

        // 3. TagActionGroup DB CRUD + built-in seeding
        let initialGroups = try await db.fetchTagActionGroups()
        XCTAssertEqual(initialGroups.count, TagActionGroup.builtIns.count)
        XCTAssertEqual(Set(initialGroups.map(\.id)), Set(TagActionGroup.builtIns.map(\.id)))

        var customGroup = TagActionGroup(
            name: "Vinyl Rip Cleanup",
            description: "Normalize spacing and strip vinyl tags",
            steps: [
                TagActionStep(kind: .trimAndNormalize, fields: [.title, .album]),
                TagActionStep(kind: .regexReplace, fields: [.title], parameterA: "\\s*\\[Vinyl\\]", parameterB: "")
            ],
            isBuiltIn: false
        )
        try await db.upsertTagActionGroup(customGroup)
        let fetchedCustom = try await db.fetchTagActionGroup(id: customGroup.id)
        XCTAssertEqual(fetchedCustom, customGroup)

        let afterInsertGroups = try await db.fetchTagActionGroups()
        XCTAssertEqual(afterInsertGroups.count, TagActionGroup.builtIns.count + 1)

        // Update custom group
        customGroup.name = "Vinyl Rip Cleanup v2"
        customGroup.steps.append(TagActionStep(kind: .generateSortTags, fields: [], flag: false))
        try await db.upsertTagActionGroup(customGroup)
        let updatedCustom = try await db.fetchTagActionGroup(id: customGroup.id)
        XCTAssertEqual(updatedCustom?.name, "Vinyl Rip Cleanup v2")
        XCTAssertEqual(updatedCustom?.steps.count, 3)

        // Delete custom group
        try await db.deleteTagActionGroup(id: customGroup.id)
        let deletedCustom = try await db.fetchTagActionGroup(id: customGroup.id)
        XCTAssertNil(deletedCustom)
        let afterDeleteCustom = try await db.fetchTagActionGroups()
        XCTAssertEqual(afterDeleteCustom.count, TagActionGroup.builtIns.count)

        // Delete all groups -> fetchTagActionGroups() re-seeds builtIns cleanly when empty
        for grp in afterDeleteCustom {
            try await db.deleteTagActionGroup(id: grp.id)
        }
        let reseeded = try await db.fetchTagActionGroups()
        XCTAssertEqual(reseeded.count, TagActionGroup.builtIns.count)

        await db.close()
    }

    func testIdempotentV1SchemaMigrationAndResilientPreferencesDecoding() async throws {
        let dir = try tempDirURL()
        defer { try? FileManager.default.removeItem(at: dir) }

        let dbURL = dir.appendingPathComponent("legacy-v1.sqlite")
        let legacySourceID = UUID()
        let legacyTrackID = UUID()

        // Create an authentic legacy v1 SQLite DB directly via sqlite3 (missing dynamic_range_dr, peak_to_loudness_ratio, is_inbox, tag_action_groups, library_stats_totals)
        var rawHandle: OpaquePointer?
        XCTAssertEqual(sqlite3_open_v2(dbURL.path, &rawHandle, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nil), SQLITE_OK)
        guard let h = rawHandle else {
            XCTFail("Failed to open raw v1 SQLite DB")
            return
        }

        let v1SQL = """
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
            last_scan_date REAL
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
        CREATE TABLE app_preferences (
            key TEXT PRIMARY KEY,
            value_json TEXT NOT NULL,
            updated_at REAL NOT NULL
        );
        INSERT INTO schema_version(version, applied_at) VALUES (1, 1700000000);
        INSERT INTO sources(id, name, root_path, is_external, is_network, is_online, management_mode, managed_pattern, filter_json, watch_enabled)
        VALUES ('\(legacySourceID.uuidString)', 'Legacy Archive', '/Volumes/Legacy', 0, 0, 1, 'nonDestructive', '%title%', '{}', 1);
        INSERT INTO tracks(
            id, source_id, file_path, is_offline, file_size, date_added, date_modified, is_corrupt,
            format, tag_types_json, codec_name, sample_rate, bit_depth, channels, bitrate_kbps, duration_seconds,
            is_lossless, is_hires, artwork_width, artwork_height, has_front_cover, has_back_cover, has_booklet,
            title, artists_json, album, album_artists_json, genres_json, is_compilation, is_gapless,
            composers_json, conductors_json, performers_json, moods_json, styles_json, custom_fields_json,
            rating, play_count, skip_count, is_loved,
            artist_display, album_artist_display, genre_display, composer_display,
            effective_sort_title, effective_sort_album, effective_sort_artist, effective_sort_album_artist, effective_sort_composer
        ) VALUES (
            '\(legacyTrackID.uuidString)', '\(legacySourceID.uuidString)', '/Volumes/Legacy/Blue.flac', 0, 50000000, 1700000000, 1700000000, 0,
            'flac', '["vorbis"]', 'FLAC', 96000, 24, 2, 2600, 320.0,
            1, 1, 0, 0, 0, 0, 0,
            'Blue in Green', '["Miles Davis"]', 'Kind of Blue', '["Miles Davis"]', '["Jazz"]', 0, 0,
            '[]', '[]', '[]', '[]', '[]', '{}',
            100, 12, 0, 1,
            'Miles Davis', 'Miles Davis', 'Jazz', '',
            'Blue in Green', 'Kind of Blue', 'Miles Davis', 'Miles Davis', ''
        );
        INSERT INTO app_preferences(key, value_json, updated_at) VALUES (
            'app_preferences',
            '{"hasCompletedOnboarding":true,"tagWritePolicy":"canWriteTags","crossfadeSeconds":4.5,"lastFMUsername":"audiophile","replayGain":{"mode":"album","preampDb":-1.5}}',
            1700000000
        );
        """

        var errMsg: UnsafeMutablePointer<CChar>?
        let execRC = sqlite3_exec(h, v1SQL, nil, nil, &errMsg)
        if execRC != SQLITE_OK {
            let msg = errMsg.map { String(cString: $0) } ?? "unknown error"
            if let errMsg { sqlite3_free(errMsg) }
            sqlite3_close_v2(h)
            XCTFail("Failed to seed legacy v1 DB: \(msg)")
            return
        }
        sqlite3_close_v2(h)

        // Open with LibraryDatabase -> runs idempotent v1 -> v2 migrations cleanly
        let db = try LibraryDatabase(url: dbURL)

        let migratedSource = try await db.fetchSource(id: legacySourceID)
        XCTAssertNotNil(migratedSource)
        XCTAssertEqual(migratedSource?.name, "Legacy Archive")
        XCTAssertEqual(migratedSource?.isInbox, false)

        let migratedTrack = try await db.fetchTrack(id: legacyTrackID)
        XCTAssertNotNil(migratedTrack)
        XCTAssertEqual(migratedTrack?.title, "Blue in Green")
        XCTAssertNil(migratedTrack?.dynamicRangeDR)
        XCTAssertNil(migratedTrack?.peakToLoudnessRatio)

        // Materialized stats rebuilt automatically from pre-existing v1 tracks
        let migratedStats = try await db.fetchLibraryStats()
        XCTAssertEqual(migratedStats.totalTracks, 1)
        XCTAssertEqual(migratedStats.totalAlbums, 1)
        XCTAssertEqual(migratedStats.totalArtists, 1)
        XCTAssertEqual(migratedStats.totalGenres, 1)
        XCTAssertEqual(migratedStats.hiResTrackCount, 1)
        XCTAssertEqual(migratedStats.losslessTrackCount, 1)

        // Resilient AppPreferences decoding preserves legacy keys and fills defaults for newly added fields (e.g. discordApplicationID)
        let prefs = try await db.fetchPreferences()
        XCTAssertTrue(prefs.hasCompletedOnboarding)
        XCTAssertEqual(prefs.tagWritePolicy, .canWriteTags)
        XCTAssertEqual(prefs.crossfadeSeconds, 4.5, accuracy: 0.001)
        XCTAssertEqual(prefs.lastFMUsername, "audiophile")
        XCTAssertEqual(prefs.discordApplicationID, "")
        XCTAssertEqual(prefs.replayGain.mode, .album)
        XCTAssertEqual(prefs.replayGain.preampDb, -1.5, accuracy: 0.001)
        XCTAssertEqual(prefs.replayGain.preventClipping, true)

        // Tag action groups table created & seeded with built-ins
        let groups = try await db.fetchTagActionGroups()
        XCTAssertEqual(groups.count, TagActionGroup.builtIns.count)

        // Persist newly migrated columns on existing rows
        var updatedSource = migratedSource!
        updatedSource.isInbox = true
        try await db.upsertSource(updatedSource)

        var updatedTrack = migratedTrack!
        updatedTrack.dynamicRangeDR = 13
        updatedTrack.peakToLoudnessRatio = 14.2
        try await db.upsertTrack(updatedTrack)

        await db.close()

        // Re-open a second time to verify migrations are 100% idempotent
        let reopened = try LibraryDatabase(url: dbURL)
        let reopenedSource = try await reopened.fetchSource(id: legacySourceID)
        let reopenedTrack = try await reopened.fetchTrack(id: legacyTrackID)
        XCTAssertEqual(reopenedSource?.isInbox, true)
        XCTAssertEqual(reopenedTrack?.dynamicRangeDR, 13)
        XCTAssertEqual(reopenedTrack?.peakToLoudnessRatio, 14.2)
        await reopened.close()
    }

    func testMaterializedLibraryStatsConsistencyAcrossMutations() async throws {
        let db = try LibraryDatabase.inMemory()
        let src1 = LibrarySource(name: "Source 1", rootPath: "/Volumes/S1")
        let src2 = LibrarySource(name: "Source 2", rootPath: "/Volumes/S2")
        try await db.upsertSource(src1)
        try await db.upsertSource(src2)

        func assertStatsMatchRebuild(_ label: String) async throws {
            let cached = try await db.fetchLibraryStats()
            let rebuilt = try await db.rebuildLibraryStats()
            XCTAssertEqual(cached.totalTracks, rebuilt.totalTracks, "\(label): totalTracks")
            XCTAssertEqual(cached.totalAlbums, rebuilt.totalAlbums, "\(label): totalAlbums")
            XCTAssertEqual(cached.totalArtists, rebuilt.totalArtists, "\(label): totalArtists")
            XCTAssertEqual(cached.totalGenres, rebuilt.totalGenres, "\(label): totalGenres")
            XCTAssertEqual(cached.totalDurationSeconds, rebuilt.totalDurationSeconds, accuracy: 1e-6, "\(label): duration")
            XCTAssertEqual(cached.totalBytes, rebuilt.totalBytes, "\(label): bytes")
            XCTAssertEqual(cached.hiResTrackCount, rebuilt.hiResTrackCount, "\(label): hiRes")
            XCTAssertEqual(cached.losslessTrackCount, rebuilt.losslessTrackCount, "\(label): lossless")
            XCTAssertEqual(cached.offlineTrackCount, rebuilt.offlineTrackCount, "\(label): offline")
            XCTAssertEqual(cached.corruptTrackCount, rebuilt.corruptTrackCount, "\(label): corrupt")
        }

        try await assertStatsMatchRebuild("empty")

        var t1 = Track(sourceID: src1.id, filePath: "/Volumes/S1/1.flac", fileSize: 40_000, format: .flac, sampleRate: 96000, bitDepth: 24, durationSeconds: 200, isLossless: true, isHiRes: true, title: "A", artists: ["Miles Davis", "miles davis"], album: "Kind of Blue", albumArtists: ["Miles Davis"], genres: ["Jazz", "Modal"])
        let t2 = Track(sourceID: src1.id, filePath: "/Volumes/S1/2.flac", fileSize: 30_000, format: .flac, sampleRate: 44100, bitDepth: 16, durationSeconds: 180, isLossless: true, title: "B", artists: ["Miles Davis"], album: "Kind of Blue", albumArtists: ["Miles Davis"], genres: ["Jazz"])
        let t3 = Track(sourceID: src2.id, filePath: "/Volumes/S2/3.mp3", fileSize: 8_000, isCorrupt: true, format: .mp3, durationSeconds: 150, isLossless: false, title: "C", artists: ["Björk"], album: "Homogenic", albumArtists: ["Björk"], genres: ["Electronic"])

        try await db.upsertTracks([t1, t2, t3])
        try await assertStatsMatchRebuild("after initial batch insert")

        // Update t1: change album, artist, genre, duration, format, corrupt flag
        t1.album = "Bitches Brew"
        t1.artists = ["John Coltrane"]
        t1.albumArtists = ["John Coltrane"]
        t1.genres = ["Fusion"]
        t1.durationSeconds = 400
        t1.isCorrupt = true
        try await db.upsertTrack(t1)
        try await assertStatsMatchRebuild("after track update")

        // Toggle source 1 offline twice (idempotent) then back online
        try await db.markSourceOffline(sourceID: src1.id, isOffline: true)
        try await assertStatsMatchRebuild("after markSourceOffline(true) #1")
        try await db.markSourceOffline(sourceID: src1.id, isOffline: true)
        try await assertStatsMatchRebuild("after markSourceOffline(true) #2")
        try await db.markSourceOffline(sourceID: src1.id, isOffline: false)
        try await assertStatsMatchRebuild("after markSourceOffline(false)")

        // Delete a single track
        try await db.deleteTrack(id: t2.id)
        try await assertStatsMatchRebuild("after deleteTrack")

        // Delete source 2 with its tracks
        try await db.deleteSource(id: src2.id, deleteTracks: true)
        try await assertStatsMatchRebuild("after deleteSource(deleteTracks: true)")

        // Delete remaining track -> back to exact zeros
        try await db.deleteTrack(id: t1.id)
        try await assertStatsMatchRebuild("after deleting all tracks")
        let finalStats = try await db.fetchLibraryStats()
        XCTAssertEqual(finalStats.totalTracks, 0)
        XCTAssertEqual(finalStats.totalAlbums, 0)
        XCTAssertEqual(finalStats.totalArtists, 0)
        XCTAssertEqual(finalStats.totalGenres, 0)
        XCTAssertEqual(finalStats.totalDurationSeconds, 0.0)
    }

    func testIdempotentV2ToV3FTSSchemaMigration() async throws {
        let dir = try tempDirURL()
        defer { try? FileManager.default.removeItem(at: dir) }

        let dbURL = dir.appendingPathComponent("legacy-v2.sqlite")
        let track1ID = UUID()
        let track2ID = UUID()

        // Create an authentic v2 SQLite DB with tracks_fts WITHOUT prefix='2 3'
        var rawHandle: OpaquePointer?
        XCTAssertEqual(sqlite3_open_v2(dbURL.path, &rawHandle, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nil), SQLITE_OK)
        guard let h = rawHandle else {
            XCTFail("Failed to open raw v2 SQLite DB")
            return
        }

        let v2SQL = """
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
            last_scan_date REAL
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
        CREATE VIRTUAL TABLE tracks_fts USING fts5(
            track_id UNINDEXED,
            title,
            artists,
            album,
            album_artists,
            genres,
            composers,
            work,
            movement,
            conductors,
            performers,
            comment,
            record_label,
            moods,
            styles,
            file_path,
            custom_values,
            tokenize='unicode61 remove_diacritics 2'
        );
        INSERT INTO schema_version(version, applied_at) VALUES (2, 1700000000);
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
            '\(track1ID.uuidString)', '/Volumes/Music/Quasar.flac', 0, 42000000, 1700000000, 1700000000, 0,
            'flac', '["vorbis"]', 'FLAC', 96000, 24, 2, 2600, 310.0,
            1, 1, 14, 15.2,
            0, 0, 0, 0, 0,
            'Quasar Nocturne', '["Zephyrus Quartet"]', 'Celestial Echoes', '["Zephyrus Quartet"]', '["Jazz"]', 0, 0,
            '[]', '[]', '[]', '["Nocturnal"]', '[]', '{"PRESSING":["First Japan"]}',
            100, 4, 0, 1,
            'Zephyrus Quartet', 'Zephyrus Quartet', 'Jazz', '',
            'Quasar Nocturne', 'Celestial Echoes', 'Zephyrus Quartet', 'Zephyrus Quartet', ''
        );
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
            '\(track2ID.uuidString)', '/Volumes/Music/Cafe.flac', 0, 30000000, 1700000000, 1700000000, 0,
            'flac', '["vorbis"]', 'FLAC', 44100, 16, 2, 950, 220.0,
            1, 0, 11, 12.1,
            0, 0, 0, 0, 0,
            'Café Resonance', '["Ensemble Lumière"]', 'Acoustic Impressions', '["Ensemble Lumière"]', '["Ambient"]', 0, 0,
            '[]', '[]', '[]', '[]', '[]', '{}',
            80, 1, 0, 0,
            'Ensemble Lumière', 'Ensemble Lumière', 'Ambient', '',
            'Café Resonance', 'Acoustic Impressions', 'Ensemble Lumière', 'Ensemble Lumière', ''
        );
        INSERT INTO tracks_fts(rowid, track_id, title, artists, album, album_artists, genres, composers, work, movement, conductors, performers, comment, record_label, moods, styles, file_path, custom_values)
        SELECT rowid, id, title, artist_display, album, album_artist_display, genre_display, composer_display, '', '', '', '', '', '', '', '', file_path, '' FROM tracks;
        """

        var errMsg: UnsafeMutablePointer<CChar>?
        let execRC = sqlite3_exec(h, v2SQL, nil, nil, &errMsg)
        if execRC != SQLITE_OK {
            let msg = errMsg.map { String(cString: $0) } ?? "unknown error"
            if let errMsg { sqlite3_free(errMsg) }
            sqlite3_close_v2(h)
            XCTFail("Failed to seed legacy v2 DB: \(msg)")
            return
        }
        sqlite3_close_v2(h)

        func inspectSchema(at url: URL) throws -> (maxVersion: Int, ftsSQL: String) {
            var handle: OpaquePointer?
            XCTAssertEqual(sqlite3_open_v2(url.path, &handle, SQLITE_OPEN_READONLY, nil), SQLITE_OK)
            guard let h = handle else {
                throw SonoKeepError.databaseError("Unable to open migrated DB for inspection")
            }
            defer { sqlite3_close_v2(h) }

            var verStmt: OpaquePointer?
            XCTAssertEqual(sqlite3_prepare_v2(h, "SELECT MAX(version) FROM schema_version;", -1, &verStmt, nil), SQLITE_OK)
            defer { if let verStmt { sqlite3_finalize(verStmt) } }
            var maxVer = 0
            if let verStmt, sqlite3_step(verStmt) == SQLITE_ROW {
                maxVer = Int(sqlite3_column_int(verStmt, 0))
            }

            var ftsStmt: OpaquePointer?
            XCTAssertEqual(sqlite3_prepare_v2(h, "SELECT sql FROM sqlite_master WHERE type = 'table' AND name = 'tracks_fts';", -1, &ftsStmt, nil), SQLITE_OK)
            defer { if let ftsStmt { sqlite3_finalize(ftsStmt) } }
            var sqlStr = ""
            if let ftsStmt, sqlite3_step(ftsStmt) == SQLITE_ROW, let ptr = sqlite3_column_text(ftsStmt, 0) {
                sqlStr = String(cString: ptr)
            }
            return (maxVer, sqlStr)
        }

        // First open: triggers v2 -> v3 migration
        let db1 = try LibraryDatabase(url: dbURL)
        let stats1 = try await db1.fetchLibraryStats()
        XCTAssertEqual(stats1.totalTracks, 2)

        // Verify post-migration FTS searchability (prefix 2-char, 3-char, diacritic-insensitive, and scoped)
        let prefix2Hits = try await db1.searchTracks(query: "qu")
        XCTAssertEqual(prefix2Hits.map(\.id), [track1ID])
        let prefix3Hits = try await db1.searchTracks(query: "zep")
        XCTAssertEqual(prefix3Hits.map(\.id), [track1ID])
        let diacriticHits = try await db1.searchTracks(query: "artist:lumiere")
        XCTAssertEqual(diacriticHits.map(\.id), [track2ID])
        let customFieldHits = try await db1.searchTracks(query: "\"First Japan\"")
        XCTAssertEqual(customFieldHits.map(\.id), [track1ID])

        await db1.close()

        let inspected1 = try inspectSchema(at: dbURL)
        XCTAssertEqual(inspected1.maxVersion, LibraryDatabase.currentSchemaVersion)
        XCTAssertTrue(inspected1.ftsSQL.contains("prefix='2 3'"), "Expected migrated tracks_fts DDL to contain prefix='2 3', got: \(inspected1.ftsSQL)")

        // Second open: verify idempotency (no error, schema remains current with prefix='2 3', FTS search still works)
        let db2 = try LibraryDatabase(url: dbURL)
        let inspected2 = try inspectSchema(at: dbURL)
        XCTAssertEqual(inspected2.maxVersion, LibraryDatabase.currentSchemaVersion)
        XCTAssertTrue(inspected2.ftsSQL.contains("prefix='2 3'"))

        let reopenHits = try await db2.searchTracks(query: "title:quasar dr:>=12")
        XCTAssertEqual(reopenHits.map(\.id), [track1ID])
        let reopenHits2 = try await db2.searchTracks(query: "cafe")
        XCTAssertEqual(reopenHits2.map(\.id), [track2ID])

        await db2.close()
    }

    func testUpsertTracks500PlusDeterministicMergeAndSearch() async throws {
        let dir = try tempDirURL()
        defer { try? FileManager.default.removeItem(at: dir) }

        let dbURL = dir.appendingPathComponent("batch-merge-600.sqlite")
        let db = try LibraryDatabase(url: dbURL)

        let total = 600
        var batch: [Track] = []
        batch.reserveCapacity(total)
        let needleID = UUID()

        for i in 0..<total {
            if i == 437 {
                batch.append(Track(
                    id: needleID,
                    filePath: "/Volumes/Music/Batch/Needle_437.flac",
                    format: .flac,
                    sampleRate: 96000,
                    bitDepth: 24,
                    durationSeconds: 295.0,
                    isLossless: true,
                    isHiRes: true,
                    dynamicRangeDR: 14,
                    title: "Solstice Resonance",
                    artists: ["Halcyon Quintet"],
                    album: "Equinox Cycles",
                    albumArtists: ["Halcyon Quintet"],
                    genres: ["Jazz"],
                    year: 1974
                ))
            } else {
                batch.append(Track(
                    filePath: "/Volumes/Music/Batch/Track_\(i).flac",
                    format: .flac,
                    sampleRate: 44100,
                    bitDepth: 16,
                    durationSeconds: 210.0,
                    isLossless: true,
                    dynamicRangeDR: 8 + (i % 6),
                    title: "Etude Number \(i)",
                    artists: ["Chamber Group \(i % 25)"],
                    album: "Studio Archive \(i / 10)",
                    albumArtists: ["Chamber Group \(i % 25)"],
                    genres: ["Classical"],
                    year: 1980 + (i % 30)
                ))
            }
        }

        // Single upsertTracks >= 500 triggers deterministic FTS merge + ANALYZE without manual checkpointWAL()
        try await db.upsertTracks(batch)
        let storedCount = try await db.fetchTrackCount()
        XCTAssertEqual(storedCount, total)

        let prefixStart = CFAbsoluteTimeGetCurrent()
        let prefixHits = try await db.searchTracks(query: "sol hal")
        let prefixElapsedMs = (CFAbsoluteTimeGetCurrent() - prefixStart) * 1000.0
        XCTAssertEqual(prefixHits.map(\.id), [needleID])
        XCTAssertLessThan(prefixElapsedMs, timeLimit(50))

        let scopedStart = CFAbsoluteTimeGetCurrent()
        let scopedHits = try await db.searchTracks(query: "album:\"Studio Archive 42\" -title:\"Etude Number 425\"")
        let scopedElapsedMs = (CFAbsoluteTimeGetCurrent() - scopedStart) * 1000.0
        XCTAssertEqual(scopedHits.count, 9)
        XCTAssertFalse(scopedHits.contains { $0.title == "Etude Number 425" })
        XCTAssertLessThan(scopedElapsedMs, timeLimit(50))

        await db.close()
    }

    func testPreMigrationBackupRegistersMacLocalizedCollationForIndexedV4Database() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("SonoKeepMacLocalizedBackupTest-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let dbURL = dir.appendingPathComponent("library.sqlite")

        // Create a real populated database with all MAC_LOCALIZED indexes, then stamp schema_version = 4
        // to reproduce opening a real Build 4 database on macOS with active MAC_LOCALIZED indexes.
        let seededID = UUID()
        do {
            let db = try LibraryDatabase(url: dbURL)
            try await db.upsertTrack(Track(
                id: seededID,
                filePath: "/Volumes/Music/CollationTest/01-Cafe.flac",
                format: .flac,
                sampleRate: 44100,
                bitDepth: 16,
                durationSeconds: 185.0,
                isLossless: true,
                title: "Café del Mar",
                artists: ["Älpha Trio"],
                album: "Überblick",
                albumArtists: ["Älpha Trio"],
                genres: ["Ambient"],
                year: 2024
            ))
            await db.close()
        }

        // Simulate a v4 database waiting to migrate to v5
        var raw: OpaquePointer?
        XCTAssertEqual(sqlite3_open_v2(dbURL.path, &raw, SQLITE_OPEN_READWRITE, nil), SQLITE_OK)
        let h = try XCTUnwrap(raw)
        XCTAssertEqual(sqlite3_exec(h, "DELETE FROM schema_version; INSERT INTO schema_version(version, applied_at) VALUES (4, 1700000000);", nil, nil, nil), SQLITE_OK)
        sqlite3_close_v2(h)

        // Reopening must succeed (registering MAC_LOCALIZED on the backup handle before PRAGMA quick_check)
        let migrated = try LibraryDatabase(url: dbURL)
        let backupURL = LibraryDatabase.preMigrationBackupURL(for: dbURL, targetVersion: LibraryDatabase.currentSchemaVersion)
        XCTAssertTrue(FileManager.default.fileExists(atPath: backupURL.path), "Pre-migration backup file must be created")

        let fetched = try await migrated.fetchTrack(id: seededID)
        XCTAssertEqual(fetched?.title, "Café del Mar")
        let healthy = try await migrated.checkIntegrity(full: true)
        XCTAssertTrue(healthy)
        await migrated.close()
    }

    /// "*.flac" was compared with the whole path and matched nothing, so the next scan found no song at all.
    func testFilePatternsOfAFolderWork() {
        func takes(_ path: String, include: [String] = [], exclude: [String] = []) -> Bool {
            SourceFilter(includePatterns: include, excludePatterns: exclude).matchesPath(path)
        }
        let song = "/Volumes/Music/Artist/Live/CD1/01 Song.flac"
        XCTAssertTrue(takes(song, include: ["*.flac"]))
        XCTAssertTrue(takes(song, include: ["*.mp3", "01*"]))
        XCTAssertFalse(takes(song, include: ["*.mp3"]))
        XCTAssertFalse(takes(song, exclude: ["*.flac"]))
        for folder in ["*/Live/*", "Live/*", "**/Live/**", "/Volumes/Music/Artist/*", "Artist/*/CD1/*"] {
            XCTAssertFalse(takes(song, exclude: [folder]), folder)
        }
        for part in ["**Live**", "**live**song**"] {
            XCTAssertFalse(takes(song, exclude: [part]), part)
            XCTAssertTrue(takes(song, include: [part]), part)
        }
        for other in ["**Demo**", "*/Demo/*", "Liv/*", "/Volumes/Other/*", "CD?/*.mp3", "Live/*.flac"] {
            XCTAssertTrue(takes(song, exclude: [other]), other)
        }
        XCTAssertFalse(takes("/Volumes/Music/.Trashes/501/a.flac", exclude: SourceFilter().excludePatterns))
        XCTAssertFalse(takes("/Volumes/Music/._a.flac", exclude: ["*/._*"]))
    }

    func testUpsertSmartPlaylistUnlessOlderRejectsOlderPreservesMacFolderAndBumpsResurrectionTimestamp() async throws {
        let db = try LibraryDatabase.inMemory()
        let folder = PlaylistFolder(name: "Audiophile")
        try await db.upsertPlaylistFolder(folder)

        let t1 = Date(timeIntervalSince1970: 1_700_000_100)
        let original = SmartPlaylist(
            name: "Mac Rules",
            folderID: folder.id,
            rootGroup: SmartRuleGroup(children: [
                .predicate(SmartRulePredicate(field: .rating, op: .greaterThanOrEqual, value: "80"))
            ]),
            dateCreated: t1,
            dateModified: t1
        )
        try await db.upsertSmartPlaylist(original, originDeviceID: "mac")

        // 1. Older incoming edit must be rejected without modifying stored playlist
        var olderIncoming = original
        olderIncoming.name = "Stale Phone Edit"
        olderIncoming.folderID = nil
        olderIncoming.dateModified = t1.addingTimeInterval(-60)
        let appliedOlder = try await db.upsertSmartPlaylistUnlessOlder(olderIncoming, originDeviceID: "iphone-1")
        XCTAssertFalse(appliedOlder)
        let fetchedAfterOlder = try await db.fetchSmartPlaylist(id: original.id)
        let afterOlder = try XCTUnwrap(fetchedAfterOlder)
        XCTAssertEqual(afterOlder.name, "Mac Rules")
        XCTAssertEqual(afterOlder.folderID, folder.id)
        XCTAssertEqual(afterOlder.dateModified.timeIntervalSince1970, t1.timeIntervalSince1970, accuracy: 0.001)

        // 2. Newer incoming edit is applied while preserving Mac's local folderID
        var newerIncoming = original
        newerIncoming.name = "Phone Updated"
        newerIncoming.folderID = nil
        newerIncoming.dateModified = t1.addingTimeInterval(60)
        let appliedNewer = try await db.upsertSmartPlaylistUnlessOlder(newerIncoming, originDeviceID: "iphone-1")
        XCTAssertTrue(appliedNewer)
        let fetchedAfterNewer = try await db.fetchSmartPlaylist(id: original.id)
        let afterNewer = try XCTUnwrap(fetchedAfterNewer)
        XCTAssertEqual(afterNewer.name, "Phone Updated")
        XCTAssertEqual(afterNewer.folderID, folder.id, "Incoming phone edit must preserve Mac folderID")
        XCTAssertEqual(afterNewer.dateModified.timeIntervalSince1970, t1.addingTimeInterval(60).timeIntervalSince1970, accuracy: 0.001)

        // 3. Deleting writes a tombstone in change_log; resurrecting must bump dateModified strictly past tombstone updated_at
        try await db.deleteSmartPlaylist(id: original.id, originDeviceID: "mac")
        let deletedLookup = try await db.fetchSmartPlaylist(id: original.id)
        XCTAssertNil(deletedLookup)
        let changeEntries = try await db.fetchChangeLog(afterSeq: 0)
        let originalIDString = original.id.uuidString
        let matchedTombstone = changeEntries.last(where: { entry in
            entry.entityType == .smartPlaylist && entry.entityID == originalIDString && entry.op == .delete
        })
        let tombstone = try XCTUnwrap(matchedTombstone)

        var resurrected = original
        resurrected.name = "Resurrected From Phone"
        resurrected.folderID = nil
        resurrected.dateModified = tombstone.updatedAt.addingTimeInterval(-300)
        let appliedResurrection = try await db.upsertSmartPlaylistUnlessOlder(resurrected, originDeviceID: "iphone-2")
        XCTAssertTrue(appliedResurrection)
        let fetchedRestored = try await db.fetchSmartPlaylist(id: original.id)
        let restored = try XCTUnwrap(fetchedRestored)
        XCTAssertEqual(restored.name, "Resurrected From Phone")
        XCTAssertGreaterThan(
            restored.dateModified.timeIntervalSince1970,
            tombstone.updatedAt.timeIntervalSince1970,
            "Resurrected smart playlist must bump dateModified strictly past tombstone change_log.updated_at"
        )
        await db.close()
    }

    func testPruneChangeLogRemovesOnlyEntriesUpToSeq() async throws {
        let db = try LibraryDatabase.inMemory()
        for index in 1...4 {
            try await db.upsertTrack(
                Track(filePath: "/Music/track-\(index).flac", format: .flac, title: "Track \(index)"),
                originDeviceID: "mac"
            )
        }

        let initial = try await db.fetchChangeLog(afterSeq: 0)
        XCTAssertEqual(initial.count, 4)
        let seqs = initial.map(\.seq)
        XCTAssertEqual(seqs, seqs.sorted())
        let latestBefore = try await db.latestChangeLogSeq()
        XCTAssertEqual(latestBefore, seqs[3])

        // Prune first two entries; entries > seqs[1] must remain intact
        try await db.pruneChangeLog(upToSeq: seqs[1])
        let remaining = try await db.fetchChangeLog(afterSeq: 0)
        XCTAssertEqual(remaining.map(\.seq), [seqs[2], seqs[3]])
        let latestAfterPartial = try await db.latestChangeLogSeq()
        XCTAssertEqual(latestAfterPartial, seqs[3])

        // Prune everything up to the latest seq
        try await db.pruneChangeLog(upToSeq: seqs[3])
        let afterFullPrune = try await db.fetchChangeLog(afterSeq: 0)
        XCTAssertTrue(afterFullPrune.isEmpty)
        let latestAfterFull = try await db.latestChangeLogSeq()
        XCTAssertEqual(latestAfterFull, 0)

        // Subsequent mutations continue cleanly and pruning upToSeq: 0 is a no-op
        try await db.upsertTrack(
            Track(filePath: "/Music/track-5.flac", format: .flac, title: "Track 5"),
            originDeviceID: "mac"
        )
        try await db.pruneChangeLog(upToSeq: 0)
        let afterNewWrite = try await db.fetchChangeLog(afterSeq: 0)
        XCTAssertEqual(afterNewWrite.count, 1)
        XCTAssertGreaterThan(afterNewWrite[0].seq, seqs[3])
        await db.close()
    }

    func testUpsertVirtualTagReplacesConflictingKeyWithDifferentID() async throws {
        let db = try LibraryDatabase.inMemory()
        let own = VirtualTagDefinition(key: "shelf", displayName: "Shelf", expression: "genre")
        let imported = VirtualTagDefinition(key: "shelf", displayName: "Shelf", expression: "album")
        let after = VirtualTagDefinition(key: "after_shelf", displayName: "After", expression: "title")

        try await db.upsertVirtualTag(own)
        try await db.upsertVirtualTag(imported)
        try await db.upsertVirtualTag(after)

        let postImport = try await db.fetchVirtualTags()
        XCTAssertEqual(postImport.filter { $0.key == "shelf" }.map(\.expression), ["album"])
        XCTAssertTrue(postImport.contains(after))

        // Undo restores the original tag (same key, original id) and removes added ids
        try await db.upsertVirtualTag(own)
        try await db.deleteVirtualTag(id: imported.id)
        try await db.deleteVirtualTag(id: after.id)

        let postUndo = try await db.fetchVirtualTags()
        XCTAssertEqual(postUndo.filter { $0.key == "shelf" }, [own])
        XCTAssertFalse(postUndo.contains { $0.key == "after_shelf" })
    }
}

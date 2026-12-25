import XCTest
import SQLite3
import AVFoundation
import Network
import SonoKeepCore
import SonoKeepMetadata
import SonoKeepSync
import SonoKeepIntegrations
@testable import SonoKeep

final class MobileImportTests: XCTestCase {
    private var tempRootURL: URL!
    private var musicDirURL: URL!
    private var artworkCacheDirURL: URL!
    private var shareInboxDirURL: URL!
    private var bookmarksFileURL: URL!
    private var database: LibraryDatabase!

    override func setUpWithError() throws {
        try super.setUpWithError()
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("SonoKeepMobileImportTests-\(UUID().uuidString)", isDirectory: true)
        tempRootURL = base
        musicDirURL = base.appendingPathComponent("Music", isDirectory: true)
        artworkCacheDirURL = base.appendingPathComponent("ArtworkCache", isDirectory: true)
        shareInboxDirURL = base.appendingPathComponent("ShareInbox", isDirectory: true)
        bookmarksFileURL = base.appendingPathComponent("linked-folders.json")

        try FileManager.default.createDirectory(at: musicDirURL, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: artworkCacheDirURL, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: shareInboxDirURL, withIntermediateDirectories: true)
        database = try LibraryDatabase(inMemory: true)
    }

    override func tearDownWithError() throws {
        database?.closeSynchronously()
        database = nil
        if let tempRootURL {
            try? FileManager.default.removeItem(at: tempRootURL)
        }
        try super.tearDownWithError()
    }

    @MainActor
    private func makeManager(preferredWiFiPort: UInt16 = 0) -> MobileImportManager {
        MobileImportManager(
            database: database,
            musicDirectoryURL: musicDirURL,
            artworkCacheDirectoryURL: artworkCacheDirURL,
            shareInboxDirectoryURL: shareInboxDirURL,
            linkedFoldersStore: LinkedFoldersStore(storageURL: bookmarksFileURL),
            preferredWiFiPort: preferredWiFiPort
        )
    }

    @MainActor
    func testMobileFocusSurvivesSmartPlaylistSaveWithIdenticalMatches() async throws {
        let tracks = [
            Track(filePath: "/music/1974.flac", format: .flac, sampleRate: 96_000, bitDepth: 24,
                  isLossless: true, isHiRes: true, title: "Early", year: 1974, isLoved: true),
            Track(filePath: "/music/2002.flac", format: .flac, sampleRate: 96_000, bitDepth: 24,
                  isLossless: true, isHiRes: true, title: "Late", year: 2002, isLoved: true),
            Track(filePath: "/music/1991.flac", format: .flac, sampleRate: 96_000, bitDepth: 24,
                  isLossless: true, isHiRes: true, title: "Other Decade", year: 1991, isLoved: true),
            Track(filePath: "/music/1976.flac", format: .flac, sampleRate: 96_000, bitDepth: 24,
                  isLossless: true, isHiRes: true, title: "Unloved", year: 1976),
            Track(filePath: "/music/1975.mp3", format: .mp3, title: "Lossy", year: 1975, isLoved: true)
        ]
        let focus = CollectionFocusFilter(decades: [1970], years: [2002], formats: [.flac],
                                          sampleRatesHz: [96_000], bitDepths: [24], onlyHiRes: true, onlyLoved: true)
        let playlist = focus.toSmartPlaylist(name: "Favourite Masters")
        try await database.upsertTracks(tracks)
        let store = MobileLibraryStore(database: database, inMemory: true)
        await store.reload()
        try await store.upsertSmartPlaylist(playlist)
        let fetched = try await database.fetchSmartPlaylist(id: playlist.id)
        let saved = try XCTUnwrap(fetched)
        XCTAssertEqual(saved.name, "Favourite Masters")
        let expected = Set(tracks.filter(focus.matches).map(\.id))
        XCTAssertEqual(expected, Set([tracks[0].id, tracks[1].id]))
        let evaluated = SmartPlaylistEvaluator().evaluate(saved, tracks: tracks)
        XCTAssertEqual(Set(evaluated.map(\.id)), expected)
        XCTAssertEqual(Set(store.tracks(for: saved).map(\.id)), expected)
        XCTAssertEqual(store.smartPlaylist(by: playlist.id)?.name, saved.name)
    }

    @MainActor
    func testFreshMobileScrobblingHasNoActiveEndpointsOrSubmissions() async throws {
        let suite = "SonoKeep.scrobble.tests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let fresh = MobileScrobbleSettings.restore(from: defaults)
        XCTAssertFalse(fresh.configuration.listenBrainzEnabled)
        XCTAssertFalse(fresh.configuration.lastFMEnabled)
        XCTAssertTrue(fresh.activeServices.isEmpty)
        var incomplete = fresh
        incomplete.configuration.listenBrainzEnabled = true
        incomplete.configuration.lastFMEnabled = true
        XCTAssertTrue(incomplete.activeServices.isEmpty)
        XCTAssertThrowsError(try incomplete.validated())

        let queued = ScrobbleQueueItem(service: .listenBrainz, artist: "Local", title: "Offline", durationSeconds: 200)
        try await database.enqueueScrobble(queued)
        let controller = MobilePlaybackController(database: database, userDefaults: defaults, enableSystemIntegration: false)
        XCTAssertTrue(controller.scrobbleSettings.activeServices.isEmpty)
        XCTAssertEqual(controller.scrobbleStatusSummary, "Off")
        await controller.flushPendingScrobblesNow()
        let pending = try await database.fetchScrobbleQueue()
        XCTAssertEqual(pending.map(\.id), [queued.id])
        XCTAssertEqual(pending.first?.retryCount, 0)
    }

    // MARK: - Test 1: Content-Hash Deduplication Across Different Filenames

    @MainActor
    func testContentHashDeduplicationAcrossDifferentFilenames() async throws {
        let manager = makeManager()
        let sourceDir = tempRootURL.appendingPathComponent("SourceFiles", isDirectory: true)
        try FileManager.default.createDirectory(at: sourceDir, withIntermediateDirectories: true)

        let originalURL = sourceDir.appendingPathComponent("01 Original Title.wav")
        try writeTaggedWAV(
            to: originalURL,
            frequencyHz: 440.0,
            durationSeconds: 0.4,
            title: "First Track",
            artist: "Test Ensemble",
            album: "Dedup Album",
            trackNumber: 1,
            trackTotal: 2
        )

        // Exact byte-for-byte copy under a completely different filename
        let renamedCopyURL = sourceDir.appendingPathComponent("Completely Different Name.wav")
        try FileManager.default.copyItem(at: originalURL, to: renamedCopyURL)

        // Distinct second song with different audio content
        let secondTrackURL = sourceDir.appendingPathComponent("02 Second Track.wav")
        try writeTaggedWAV(
            to: secondTrackURL,
            frequencyHz: 523.25,
            durationSeconds: 0.4,
            title: "Second Track",
            artist: "Test Ensemble",
            album: "Dedup Album",
            trackNumber: 2,
            trackTotal: 2
        )

        let expectedHash = try SyncSHA256.hashFile(at: originalURL)

        await manager.importFileURLs([originalURL], linkFolderIfPossible: false)
        var tracks = try await database.fetchAllTracks()
        XCTAssertEqual(tracks.count, 1)
        XCTAssertEqual(tracks[0].contentSHA256, expectedHash)
        XCTAssertEqual(manager.lastImportReport?.importedCount, 1)

        // Import identical content under a different filename -> must be skipped by content SHA-256
        await manager.importFileURLs([renamedCopyURL], linkFolderIfPossible: false)
        tracks = try await database.fetchAllTracks()
        XCTAssertEqual(tracks.count, 1, "Identical audio under a different filename must not duplicate")
        XCTAssertEqual(manager.lastImportReport?.importedCount, 0)
        XCTAssertEqual(manager.lastImportReport?.duplicatesSkipped, 1)

        // Import genuinely distinct file -> must be added
        await manager.importFileURLs([secondTrackURL], linkFolderIfPossible: false)
        tracks = try await database.fetchAllTracks()
        XCTAssertEqual(tracks.count, 2)
        XCTAssertEqual(manager.lastImportReport?.importedCount, 1)
    }

    // MARK: - Test 2: DSD & WMA One-Line Refusal (Extension & Disguised Magic Bytes)

    @MainActor
    func testDSDAndWMAOneLineRefusal() async throws {
        let manager = makeManager()
        let unsupportedDir = tempRootURL.appendingPathComponent("Unsupported", isDirectory: true)
        try FileManager.default.createDirectory(at: unsupportedDir, withIntermediateDirectories: true)

        // Real DSF header ("DSD " + 28 bytes)
        let dsfURL = unsupportedDir.appendingPathComponent("Master.dsf")
        var dsfData = Data("DSD ".utf8)
        dsfData.append(Data(repeating: 0x00, count: 40))
        try dsfData.write(to: dsfURL)

        // Real DFF header ("FRM8" ... "DSD ")
        let dffURL = unsupportedDir.appendingPathComponent("Concert.dff")
        var dffData = Data("FRM8".utf8)
        dffData.append(Data(repeating: 0x00, count: 8))
        dffData.append(Data("DSD ".utf8))
        dffData.append(Data(repeating: 0x00, count: 20))
        try dffData.write(to: dffURL)

        // Real WMA/ASF header GUID
        let wmaURL = unsupportedDir.appendingPathComponent("Legacy.wma")
        var wmaData = Data([
            0x30, 0x26, 0xB2, 0x75, 0x8E, 0x66, 0xCF, 0x11,
            0xA6, 0xD9, 0x00, 0xAA, 0x00, 0x62, 0xCE, 0x6C
        ])
        wmaData.append(Data(repeating: 0x00, count: 48))
        try wmaData.write(to: wmaURL)

        // Disguised WMA/ASF bytes with a .flac extension
        let disguisedWMAURL = unsupportedDir.appendingPathComponent("Disguised.flac")
        try wmaData.write(to: disguisedWMAURL)

        // DSD (.dsf, .dff) are now supported via pure-Swift DSD-to-PCM decoding on mobile
        XCTAssertTrue(SupportedMobileFormats.isSupported(format: .dsf))
        XCTAssertTrue(SupportedMobileFormats.isSupported(format: .dff))

        await manager.importFileURLs([wmaURL], linkFolderIfPossible: false)
        XCTAssertEqual(manager.lastRefusalMessage, SupportedMobileFormats.wmaRefusalReason)
        XCTAssertFalse(manager.lastRefusalMessage?.contains("\n") ?? true, "Refusal reason must be a single line")

        await manager.importFileURLs([disguisedWMAURL], linkFolderIfPossible: false)
        XCTAssertEqual(manager.lastRefusalMessage, SupportedMobileFormats.wmaRefusalReason)

        let totalTracks = try await database.fetchTrackCount()
        XCTAssertEqual(totalTracks, 0, "Refused WMA files must never enter the library")
    }

    // MARK: - Test 3: Linked Folder Rescan Detects Newly Added Files Without Copying

    @MainActor
    func testLinkedFolderRescanDetectsNewFilesWithoutCopying() async throws {
        let manager = makeManager()
        let externalFolder = tempRootURL.appendingPathComponent("ExternalMusicFolder", isDirectory: true)
        try FileManager.default.createDirectory(at: externalFolder, withIntermediateDirectories: true)

        let track1URL = externalFolder.appendingPathComponent("01 Dawn.wav")
        try writeTaggedWAV(
            to: track1URL,
            frequencyHz: 329.63,
            durationSeconds: 0.5,
            title: "Dawn",
            artist: "Folder Artist",
            album: "Linked Sessions",
            trackNumber: 1,
            trackTotal: 2
        )

        // Add sibling .lrc and cover.png sidecars in the linked folder
        let lrcURL = externalFolder.appendingPathComponent("01 Dawn.lrc")
        try "[00:00.10]Sunlight reaches the linked folder".write(to: lrcURL, atomically: true, encoding: .utf8)
        let coverURL = externalFolder.appendingPathComponent("cover.png")
        try SampleMusicGenerator.renderCoverArtworkPNG(width: 240, height: 240).write(to: coverURL)

        // Link folder in place
        await manager.importFileURLs([externalFolder], linkFolderIfPossible: true)

        XCTAssertEqual(manager.linkedFolders.count, 1)
        XCTAssertTrue(manager.linkedFolders[0].isInPlaceLinked)
        XCTAssertFalse(manager.linkedFolders[0].bookmarkData.isEmpty)

        var tracks = try await database.fetchAllTracks()
        XCTAssertEqual(tracks.count, 1)
        XCTAssertEqual(
            URL(fileURLWithPath: tracks[0].filePath).resolvingSymlinksInPath().standardizedFileURL.path,
            track1URL.resolvingSymlinksInPath().standardizedFileURL.path,
            "Linked track must point in-place without copying"
        )

        // Verify sidecar lyrics & artwork were picked up
        let fullTrack1 = try await database.fetchTrack(id: tracks[0].id)
        XCTAssertTrue(fullTrack1?.lyricsSyncedLRC?.contains("Sunlight reaches the linked folder") == true)
        XCTAssertNotNil(fullTrack1?.artworkHash)
        if let artHash = fullTrack1?.artworkHash {
            let cachedArt = try await database.fetchArtwork(hash: artHash)
            XCTAssertNotNil(cachedArt)
            XCTAssertEqual(cachedArt?.width, 240)
        }

        // Confirm zero audio files were copied into app Music directory
        let copiedInMusicDir = try FileManager.default.contentsOfDirectory(atPath: musicDirURL.path)
        XCTAssertTrue(copiedInMusicDir.isEmpty, "Linked folder import must not copy audio files into Music directory")

        // Add a brand-new audio file into the linked folder on disk and rescan
        let track2URL = externalFolder.appendingPathComponent("02 Dusk.wav")
        try writeTaggedWAV(
            to: track2URL,
            frequencyHz: 392.00,
            durationSeconds: 0.5,
            title: "Dusk",
            artist: "Folder Artist",
            album: "Linked Sessions",
            trackNumber: 2,
            trackTotal: 2
        )

        await manager.rescanLinkedFolders()

        tracks = try await database.fetchAllTracks()
        XCTAssertEqual(tracks.count, 2, "Rescan must detect newly added files in linked folder")
        let paths = Set(tracks.map { URL(fileURLWithPath: $0.filePath).resolvingSymlinksInPath().standardizedFileURL.path })
        XCTAssertTrue(paths.contains(track1URL.resolvingSymlinksInPath().standardizedFileURL.path))
        XCTAssertTrue(paths.contains(track2URL.resolvingSymlinksInPath().standardizedFileURL.path))

        let copiedAfterRescan = try FileManager.default.contentsOfDirectory(atPath: musicDirURL.path)
        XCTAssertTrue(copiedAfterRescan.isEmpty, "Linked folder rescan must keep files in-place without copying")

        // Rescanning again with no changes stays idempotent
        await manager.rescanLinkedFolders()
        let countAfterSecondRescan = try await database.fetchTrackCount()
        XCTAssertEqual(countAfterSecondRescan, 2)
    }

    @MainActor
    func testSmallImportsReadOnlyTheirOwnAlbums() async throws {
        func song(_ title: String, album: String) -> Track {
            Track(filePath: "/music/\(UUID().uuidString).flac", title: title, artists: ["Artist"], album: album)
        }
        try await database.upsertTracks([
            song("One", album: "Été"), song("Two", album: "ÉTÉ (Disc 2)"), song("Other", album: "Winter"), song("Loose", album: "")
        ])
        let sameAlbum = await MobileImportManager.libraryTracks(sharingAlbumsWith: [song("New", album: "Été")], in: database)
        XCTAssertEqual(Set(sameAlbum.map(\.title)), ["One", "Two"])
        let untitled = await MobileImportManager.libraryTracks(sharingAlbumsWith: [song("New", album: "")], in: database)
        XCTAssertEqual(untitled.count, 4)
    }

    @MainActor
    func testEditingOrMovingALinkedFileKeepsTheSongAndItsRating() async throws {
        let manager = makeManager()
        let folder = tempRootURL.appendingPathComponent("KeepRatings", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let first = folder.appendingPathComponent("First.wav")
        let second = folder.appendingPathComponent("Second.wav")
        try writeTaggedWAV(to: first, frequencyHz: 330, durationSeconds: 0.5, title: "First",
                           artist: "Artist", album: "Album", trackNumber: 1, trackTotal: 2)
        try writeTaggedWAV(to: second, frequencyHz: 392, durationSeconds: 0.5, title: "Second",
                           artist: "Artist", album: "Album", trackNumber: 2, trackTotal: 2)
        await manager.importFileURLs([folder], linkFolderIfPossible: true)

        let imported = try await database.fetchAllTracks()
        XCTAssertEqual(imported.count, 2)
        for var track in imported {
            track.rating = 80
            track.playCount = 7
            try await database.upsertTrack(track)
        }
        let ids = Set(imported.map(\.id))

        // Another app edits one song's tags and moves the other into a subfolder.
        try writeTaggedWAV(to: first, frequencyHz: 330, durationSeconds: 0.5, title: "First (Remastered Edition)",
                           artist: "Artist", album: "Album", trackNumber: 1, trackTotal: 2)
        let subfolder = folder.appendingPathComponent("Disc 1", isDirectory: true)
        try FileManager.default.createDirectory(at: subfolder, withIntermediateDirectories: true)
        let moved = subfolder.appendingPathComponent("02 Second.wav")
        try FileManager.default.moveItem(at: second, to: moved)
        await manager.rescanLinkedFolders()

        let after = try await database.fetchAllTracks()
        XCTAssertEqual(after.count, 2, "An edited or moved file is still the same song")
        XCTAssertEqual(Set(after.map(\.id)), ids)
        XCTAssertTrue(after.allSatisfy { $0.rating == 80 && $0.playCount == 7 })
        XCTAssertTrue(after.contains { $0.title == "First (Remastered Edition)" })
        XCTAssertTrue(after.contains {
            $0.filePath == moved.resolvingSymlinksInPath().standardizedFileURL.path
                && $0.relativePath == "Disc 1/02 Second.wav"
        })

        // A folder that suddenly looks empty is probably not ready yet, so nothing is forgotten.
        let hidden = tempRootURL.appendingPathComponent("Elsewhere", isDirectory: true)
        try FileManager.default.createDirectory(at: hidden, withIntermediateDirectories: true)
        for item in try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) {
            try FileManager.default.moveItem(at: item, to: hidden.appendingPathComponent(item.lastPathComponent))
        }
        await manager.rescanLinkedFolders()
        let whileEmpty = try await database.fetchAllTracks()
        XCTAssertEqual(Set(whileEmpty.map(\.id)), ids)
        XCTAssertTrue(whileEmpty.allSatisfy(\.isOffline))

        for item in try FileManager.default.contentsOfDirectory(at: hidden, includingPropertiesForKeys: nil) {
            try FileManager.default.moveItem(at: item, to: folder.appendingPathComponent(item.lastPathComponent))
        }
        await manager.rescanLinkedFolders()
        let restored = try await database.fetchAllTracks()
        XCTAssertEqual(Set(restored.map(\.id)), ids)
        XCTAssertTrue(restored.allSatisfy { !$0.isOffline && $0.rating == 80 })

        // Deleting one file while the others are readable still removes that song.
        try FileManager.default.removeItem(at: folder.appendingPathComponent("First.wav"))
        await manager.rescanLinkedFolders()
        let remaining = try await database.fetchAllTracks()
        XCTAssertEqual(remaining.map(\.title), ["Second"])

        // The whole folder gets another name. Its songs follow, and playback still finds the folder of each song.
        let renamed = tempRootURL.appendingPathComponent("Keep My Ratings", isDirectory: true)
        try FileManager.default.moveItem(at: folder, to: renamed)
        await manager.rescanLinkedFolders()
        let followed = try await database.fetchAllTracks()
        let newRoot = renamed.resolvingSymlinksInPath().standardizedFileURL.path
        XCTAssertEqual(followed.map(\.id), remaining.map(\.id))
        XCTAssertEqual(followed.map(\.filePath), [newRoot + "/Disc 1/02 Second.wav"])
        XCTAssertTrue(followed.allSatisfy { !$0.isOffline && $0.rating == 80 })
        XCTAssertEqual(manager.linkedFolders.map(\.rootPath), [newRoot])

        // Lists of folders say where a folder is, without the system's own path to it.
        let store = MobileLibraryStore(database: database, inMemory: true)
        await store.reload()
        let disc = try XCTUnwrap(store.folderNode(atPath: newRoot + "/Disc 1"))
        XCTAssertEqual(store.location(of: disc), manager.linkedFolders[0].displayName)
    }

    func testFoldersPinnedToHomeFollowARenamedFolder() {
        func pin(_ path: String) -> MobilePinnedHomeSection {
            MobilePinnedHomeSection(source: .folder(path: path, title: "Folder"), title: "Folder")
        }
        var home = MobileHomeCustomizationStore(pinnedSections: ["/Music/Jazz", "/Music/Jazz/Live", "/Music/Jazzier"].map(pin))
        home.follow(from: "/Music/Jazz", to: "/Drive/Jazz")
        XCTAssertEqual(home.pinnedSections, ["/Drive/Jazz", "/Drive/Jazz/Live", "/Music/Jazzier"].map(pin))
    }

    /// The iPhone can start the app before it was unlocked for the first time. The list of folders can't be read then.
    func testLinkedFoldersSurviveAListThatCantBeRead() throws {
        let record = LinkedFolderRecord(displayName: "Music", rootPath: "/Music", bookmarkData: Data([1]), providerKind: .onDevice)
        LinkedFoldersStore(storageURL: bookmarksFileURL).upsert(record)

        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: bookmarksFileURL.path)
        let early = LinkedFoldersStore(storageURL: bookmarksFileURL)
        XCTAssertTrue(early.allRecords().isEmpty)
        early.updateScanStats(id: record.id, trackCount: 3, isAvailable: true)

        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: bookmarksFileURL.path)
        XCTAssertEqual(early.allRecords().map(\.id), [record.id])
        XCTAssertEqual(LinkedFoldersStore(storageURL: bookmarksFileURL).allRecords().map(\.id), [record.id])
    }

    // MARK: - Test 4: Sample Music Generation, Valid Playback & Synced LRC Verification

    @MainActor
    func testSampleMusicGenerationValidPlaybackAndLRC() async throws {
        let manager = makeManager()

        await manager.importSampleMusic()

        let tracks = try await database.fetchAllTracks()
        XCTAssertEqual(tracks.count, 7, "Sample library should include 3 lossless albums (7 tracks total)")

        var hydrated: [Track] = []
        for summaryTrack in tracks {
            let fetchedTrack = try await database.fetchTrack(id: summaryTrack.id)
            let track = try XCTUnwrap(fetchedTrack)
            hydrated.append(track)
            XCTAssertTrue(track.isLossless)
            XCTAssertTrue(track.isGapless)
            XCTAssertNotNil(track.contentSHA256)

            let fileURL = URL(fileURLWithPath: track.filePath)
            XCTAssertTrue(FileManager.default.fileExists(atPath: fileURL.path))

            // Validate container integrity via MetadataIO
            let integrity = MetadataIO.validateFileIntegrity(at: fileURL)
            XCTAssertFalse(integrity.isCorrupt, "Sample file failed integrity check: \(integrity.reason ?? "")")

            // Validate real audio readability/playback via AVAudioFile
            let audioFile = try AVAudioFile(forReading: fileURL)
            XCTAssertGreaterThan(audioFile.length, 44_100, "Sample track should have playable PCM frames")
            XCTAssertEqual(audioFile.fileFormat.channelCount, 2)
            XCTAssertEqual(audioFile.fileFormat.sampleRate, 44_100, accuracy: 1.0)

            // Validate real embedded artwork inside the audio file & cached in DB
            let embeddedArtworks = try MetadataIO.extractArtworks(from: fileURL)
            XCTAssertFalse(embeddedArtworks.isEmpty, "Sample track must carry embedded cover artwork")
            let artHash = try XCTUnwrap(track.artworkHash)
            let cachedArt = try await database.fetchArtwork(hash: artHash)
            XCTAssertNotNil(cachedArt)
            XCTAssertGreaterThan(cachedArt?.width ?? 0, 0)

            // Validate sibling .lrc file exists and parses into timestamped lines within track duration
            let lrcURL = fileURL.deletingPathExtension().appendingPathExtension("lrc")
            XCTAssertTrue(FileManager.default.fileExists(atPath: lrcURL.path))
            let lrcText = try String(contentsOf: lrcURL, encoding: .utf8)
            let parsedLRC = LyricsManager.parseLRC(lrcText)
            XCTAssertGreaterThanOrEqual(parsedLRC.lines.count, 3)
            XCTAssertTrue(parsedLRC.lines.allSatisfy { $0.timestampSeconds >= 0 && $0.timestampSeconds < track.durationSeconds })
            XCTAssertNotNil(track.lyricsSyncedLRC)
        }

        let quietHarbor = hydrated.filter { $0.album == SampleMusicGenerator.albumTitle }
        let remaster = hydrated.filter { $0.album == SampleMusicGenerator.remasterAlbumTitle }
        let classical = hydrated.filter { $0.album == SampleMusicGenerator.classicalAlbumTitle }
        XCTAssertEqual(quietHarbor.count, 4)
        XCTAssertEqual(remaster.count, 1)
        XCTAssertEqual(classical.count, 2)

        // Importing sample music again must deduplicate by SHA-256 without adding duplicate tracks
        await manager.importSampleMusic()
        let countAfterRepeat = try await database.fetchTrackCount()
        XCTAssertEqual(countAfterRepeat, 7)
    }

    // MARK: - Test 5: Live Loopback HTTP Upload Against WiFiBrowserTransferServer

    @MainActor
    func testWiFiBrowserTransferServerLoopbackUploadsAndRefusal() async throws {
        let manager = makeManager(preferredWiFiPort: 0)
        await manager.startWiFiTransferServer()
        defer { manager.stopWiFiTransferServer() }

        XCTAssertTrue(manager.isWiFiTransferRunning)
        let port = try XCTUnwrap(manager.wifiListeningPort)
        let sessionPIN = try XCTUnwrap(manager.wifiTransferPIN)
        XCTAssertEqual(sessionPIN.count, 6)
        XCTAssertGreaterThan(port, 0)

        // Another network gives the device another address. The server stays, the address on the screen follows.
        manager.refreshWiFiTransferAddress(.init(ipAddress: "192.168.7.20", interfaceName: "en0", isLocalWiFi: true))
        XCTAssertEqual(manager.wifiTransferURL, "http://192.168.7.20:\(port)")
        XCTAssertTrue(manager.isLocalWiFiAvailable)

        let sessionConfig = URLSessionConfiguration.ephemeral
        sessionConfig.timeoutIntervalForRequest = 10
        let session = URLSession(configuration: sessionConfig)

        // 1. GET / serves minimalist zero-external-resource upload HTML page
        let homeURL = URL(string: "http://127.0.0.1:\(port)/")!
        let (homeData, homeResp) = try await session.data(from: homeURL)
        let httpHome = try XCTUnwrap(homeResp as? HTTPURLResponse)
        XCTAssertEqual(httpHome.statusCode, 200)
        let html = String(decoding: homeData, as: UTF8.self)
        XCTAssertTrue(html.contains("SonoKeep Wi-Fi Transfer"))
        XCTAssertFalse(html.contains("https://"), "Upload page must have zero external resource URLs")

        // 2. Raw streaming POST /upload?filename=... with a real WAV file
        let tempDir = tempRootURL.appendingPathComponent("WiFiFixtures", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)

        let wav1URL = tempDir.appendingPathComponent("Loopback Song.wav")
        try writeTaggedWAV(
            to: wav1URL,
            frequencyHz: 440.0,
            durationSeconds: 0.4,
            title: "Loopback Song",
            artist: "Wi-Fi Tester",
            album: "Over The Air",
            trackNumber: 1,
            trackTotal: 2
        )
        let wav1Bytes = try Data(contentsOf: wav1URL)
        let wav1Hash = SyncSHA256.hashData(wav1Bytes)

        // 1b. Unauthenticated POST /upload without PIN must fail with HTTP 401 and import 0 tracks
        var unauthReq = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/upload?filename=Loopback%20Song.wav")!)
        unauthReq.httpMethod = "POST"
        unauthReq.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
        let (unauthData, unauthResp) = try await session.upload(for: unauthReq, from: wav1Bytes)
        let httpUnauth = try XCTUnwrap(unauthResp as? HTTPURLResponse)
        XCTAssertEqual(httpUnauth.statusCode, 401)
        let unauthJSON = try XCTUnwrap(try JSONSerialization.jsonObject(with: unauthData) as? [String: Any])
        XCTAssertEqual(unauthJSON["status"] as? String, "unauthorized")
        let countAfterUnauth = try await database.fetchTrackCount()
        XCTAssertEqual(countAfterUnauth, 0)

        // 1c. Query-string `?pin=...` MUST be rejected (header or HttpOnly session cookie only)
        var queryPinReq = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/upload?filename=QueryPin.wav&pin=\(sessionPIN)")!)
        queryPinReq.httpMethod = "POST"
        queryPinReq.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
        let (_, queryPinResp) = try await session.upload(for: queryPinReq, from: wav1Bytes)
        XCTAssertEqual((queryPinResp as? HTTPURLResponse)?.statusCode, 401)

        // 1d. GET /status MUST ignore X-SonoKeep-PIN and NEVER issue Set-Cookie (prevents unthrottled PIN guessing)
        var statusPinReq = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/status")!)
        statusPinReq.httpMethod = "GET"
        statusPinReq.setValue(sessionPIN, forHTTPHeaderField: "X-SonoKeep-PIN")
        let (statusPinData, statusPinResp) = try await session.data(for: statusPinReq)
        let httpStatusPin = try XCTUnwrap(statusPinResp as? HTTPURLResponse)
        XCTAssertEqual(httpStatusPin.statusCode, 200)
        XCTAssertNil(httpStatusPin.value(forHTTPHeaderField: "Set-Cookie"), "GET /status must never mint a session cookie from X-SonoKeep-PIN")
        let statusPinJSON = try XCTUnwrap(try JSONSerialization.jsonObject(with: statusPinData) as? [String: Any])
        XCTAssertEqual((statusPinJSON["recentUploads"] as? [[String: Any]])?.count, 0)

        var uploadReq = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/upload?filename=Loopback%20Song.wav")!)
        uploadReq.httpMethod = "POST"
        uploadReq.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
        uploadReq.setValue(sessionPIN, forHTTPHeaderField: "X-SonoKeep-PIN")
        let (resp1Data, resp1) = try await session.upload(for: uploadReq, from: wav1Bytes)
        let httpResp1 = try XCTUnwrap(resp1 as? HTTPURLResponse)
        XCTAssertEqual(httpResp1.statusCode, 200)
        let setCookie = httpResp1.value(forHTTPHeaderField: "Set-Cookie") ?? ""
        XCTAssertTrue(setCookie.contains("sk_wifi_session="), "Valid PIN must issue HttpOnly session cookie")
        XCTAssertTrue(setCookie.contains("HttpOnly"))
        let json1 = try XCTUnwrap(try JSONSerialization.jsonObject(with: resp1Data) as? [String: Any])
        XCTAssertEqual(json1["status"] as? String, "imported")

        let fetched1 = try await database.fetchTrack(contentSHA256: wav1Hash)
        XCTAssertNotNil(fetched1)
        XCTAssertEqual(fetched1?.title, "Loopback Song")

        // 3. Re-uploading exact same bytes under a different filename deduplicates cleanly
        var dupReq = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/upload?filename=Renamed%20Duplicate.wav")!)
        dupReq.httpMethod = "POST"
        dupReq.setValue(sessionPIN, forHTTPHeaderField: "X-SonoKeep-PIN")
        let (dupData, dupResp) = try await session.upload(for: dupReq, from: wav1Bytes)
        let httpDup = try XCTUnwrap(dupResp as? HTTPURLResponse)
        XCTAssertEqual(httpDup.statusCode, 200)
        let dupJSON = try XCTUnwrap(try JSONSerialization.jsonObject(with: dupData) as? [String: Any])
        XCTAssertEqual(dupJSON["status"] as? String, "duplicate")
        let countAfterDup = try await database.fetchTrackCount()
        XCTAssertEqual(countAfterDup, 1)

        // 4. Multipart/form-data streaming upload with a second distinct WAV track
        let wav2URL = tempDir.appendingPathComponent("Multipart Track.wav")
        try writeTaggedWAV(
            to: wav2URL,
            frequencyHz: 659.25,
            durationSeconds: 0.4,
            title: "Multipart Track",
            artist: "Wi-Fi Tester",
            album: "Over The Air",
            trackNumber: 2,
            trackTotal: 2
        )
        let wav2Bytes = try Data(contentsOf: wav2URL)
        let boundary = "SonoKeepTestBoundary-\(UUID().uuidString)"
        var multipartBody = Data()
        multipartBody.append(Data("--\(boundary)\r\n".utf8))
        multipartBody.append(Data("Content-Disposition: form-data; name=\"file\"; filename=\"Multipart Track.wav\"\r\n".utf8))
        multipartBody.append(Data("Content-Type: audio/wav\r\n\r\n".utf8))
        multipartBody.append(wav2Bytes)
        multipartBody.append(Data("\r\n--\(boundary)--\r\n".utf8))

        var mpReq = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/upload")!)
        mpReq.httpMethod = "POST"
        mpReq.setValue(sessionPIN, forHTTPHeaderField: "X-SonoKeep-PIN")
        mpReq.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        let (mpData, mpResp) = try await session.upload(for: mpReq, from: multipartBody)
        let httpMP = try XCTUnwrap(mpResp as? HTTPURLResponse)
        XCTAssertEqual(httpMP.statusCode, 200)
        let mpJSON = try XCTUnwrap(try JSONSerialization.jsonObject(with: mpData) as? [String: Any])
        XCTAssertEqual(mpJSON["status"] as? String, "imported")
        let countAfterMultipart = try await database.fetchTrackCount()
        XCTAssertEqual(countAfterMultipart, 2)

        // 5. WMA upload refused with HTTP 415 + one-line reason
        var wmaReq = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/upload?filename=OldTrack.wma")!)
        wmaReq.httpMethod = "POST"
        wmaReq.setValue(sessionPIN, forHTTPHeaderField: "X-SonoKeep-PIN")
        let wmaPayload = Data([
            0x30, 0x26, 0xB2, 0x75, 0x8E, 0x66, 0xCF, 0x11,
            0xA6, 0xD9, 0x00, 0xAA, 0x00, 0x62, 0xCE, 0x6C,
            0x00, 0x00, 0x00, 0x00
        ])
        let (wmaRespData, wmaResp) = try await session.upload(for: wmaReq, from: wmaPayload)
        let httpWMA = try XCTUnwrap(wmaResp as? HTTPURLResponse)
        XCTAssertEqual(httpWMA.statusCode, 415)
        let wmaJSON = try XCTUnwrap(try JSONSerialization.jsonObject(with: wmaRespData) as? [String: Any])
        XCTAssertEqual(wmaJSON["status"] as? String, "refused")
        XCTAssertEqual(wmaJSON["reason"] as? String, SupportedMobileFormats.wmaRefusalReason)

        // 6. Verify 5 wrong PIN attempts trigger HTTP 429 lockout and truncated raw uploads are rejected without importing
        let lockoutServer = WiFiBrowserTransferServer(
            stagingDirectory: tempDir.appendingPathComponent("LockoutStaging", isDirectory: true),
            availableBytesProvider: { 2 * 1_073_741_824 },
            onFileReceived: { _, _ in .imported(title: "ShouldNotImport", artist: "None") }
        )
        let lockoutInfo = try await lockoutServer.start(preferredPort: 0)
        defer { lockoutServer.stop() }
        XCTAssertEqual(lockoutInfo.sessionPIN.count, 6)

        // Truncated raw HTTP upload over raw TCP socket (Content-Length: 4096, only 32 bytes sent before EOF)
        let truncatedImported = await sendTruncatedRawUpload(
            port: lockoutInfo.port,
            pin: lockoutInfo.sessionPIN,
            declaredLength: 4096,
            actualPayload: Data(repeating: 0x41, count: 32)
        )
        XCTAssertEqual(truncatedImported, 400, "Truncated upload must fail cleanly with HTTP 400 and never import")

        // 5 consecutive wrong PINs from same IP trigger 429 Too Many Requests with Retry-After
        let noCookieConfig = URLSessionConfiguration.ephemeral
        noCookieConfig.httpCookieAcceptPolicy = .never
        noCookieConfig.httpShouldSetCookies = false
        let rawSession = URLSession(configuration: noCookieConfig)
        var lastStatus = 0
        for attempt in 1...5 {
            var badReq = URLRequest(url: URL(string: "http://127.0.0.1:\(lockoutInfo.port)/upload?filename=bad\(attempt).wav")!)
            badReq.httpMethod = "POST"
            badReq.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
            badReq.setValue("999999", forHTTPHeaderField: "X-SonoKeep-PIN")
            let (_, badResp) = try await rawSession.upload(for: badReq, from: Data([0, 1, 2, 3]))
            lastStatus = (badResp as? HTTPURLResponse)?.statusCode ?? 0
            if attempt < 5 {
                XCTAssertEqual(lastStatus, 401)
            } else {
                XCTAssertEqual(lastStatus, 429, "5th failed PIN attempt must lock out with HTTP 429")
                XCTAssertNotNil((badResp as? HTTPURLResponse)?.value(forHTTPHeaderField: "Retry-After"))
            }
        }

        // 7. Stop server cleanly
        manager.stopWiFiTransferServer()
        XCTAssertFalse(manager.isWiFiTransferRunning)
        XCTAssertNil(manager.wifiTransferURL)
    }

    /// The transfer page asks before it sends a file. A refusal in the middle of a large upload only shows as a lost connection.
    @MainActor
    func testTransferPageLearnsWhatIsWrongBeforeSendingAFile() async throws {
        let server = WiFiBrowserTransferServer(
            stagingDirectory: tempRootURL.appendingPathComponent("CheckStaging", isDirectory: true),
            availableBytesProvider: { 2 * 1_073_741_824 },
            onFileReceived: { _, _ in .imported(title: "None", artist: "None") }
        )
        let info = try await server.start(preferredPort: 0)
        defer { server.stop() }
        func check(_ query: String, pin: String, session: URLSession) async throws -> (Int, HTTPURLResponse) {
            var request = URLRequest(url: URL(string: "http://127.0.0.1:\(info.port)/check?\(query)")!)
            request.httpMethod = "POST"
            request.setValue(pin, forHTTPHeaderField: "X-SonoKeep-PIN")
            let (_, response) = try await session.data(for: request)
            let http = try XCTUnwrap(response as? HTTPURLResponse)
            return (http.statusCode, http)
        }
        func freshSession() -> URLSession {
            let config = URLSessionConfiguration.ephemeral
            config.httpShouldSetCookies = false
            return URLSession(configuration: config)
        }
        let wrong = try await check("filename=a.flac&size=1000", pin: "", session: freshSession())
        XCTAssertEqual(wrong.0, 401)
        let right = try await check("filename=a.flac&size=1000", pin: info.sessionPIN, session: freshSession())
        XCTAssertEqual(right.0, 200)
        XCTAssertTrue(right.1.value(forHTTPHeaderField: "Set-Cookie")?.contains("HttpOnly; SameSite=Strict") == true)
        let tooBig = try await check("filename=a.flac&size=9000000000", pin: info.sessionPIN, session: freshSession())
        XCTAssertEqual(tooBig.0, 507)
        let unsupported = try await check("filename=a.wma&size=1000", pin: info.sessionPIN, session: freshSession())
        XCTAssertEqual(unsupported.0, 415)
    }

    @MainActor
    func testASongRemovedFromALinkedFolderStaysAway() async throws {
        let manager = makeManager()
        let folder = tempRootURL.appendingPathComponent("StaysAway", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for (index, name) in ["First", "Second"].enumerated() {
            try writeTaggedWAV(to: folder.appendingPathComponent("\(name).wav"), frequencyHz: 330 + Double(index) * 60, durationSeconds: 0.5,
                               title: name, artist: "Artist", album: "Album", trackNumber: index + 1, trackTotal: 2)
        }
        await manager.importFileURLs([folder], linkFolderIfPossible: true)
        let store = MobileLibraryStore(database: database, inMemory: true)
        await store.reload()
        let second = try XCTUnwrap(store.tracks.first { $0.title == "Second" })
        try await store.deleteTracks(ids: [second.id], removeManagedLocalFiles: true)
        await manager.rescanLinkedFolders()
        var titles = try await database.fetchAllTracks().map(\.title)
        XCTAssertEqual(titles, ["First"])
        XCTAssertTrue(FileManager.default.fileExists(atPath: folder.appendingPathComponent("Second.wav").path))

        // Choosing the same folder once more brings the song back.
        await manager.importFileURLs([folder], linkFolderIfPossible: true)
        titles = try await database.fetchAllTracks().map(\.title)
        XCTAssertEqual(Set(titles), ["First", "Second"])

        // So does unlinking the folder and linking it again.
        let link = try XCTUnwrap(manager.linkedFolders.first)
        await manager.unlinkFolder(id: link.id)
        await manager.importFileURLs([folder], linkFolderIfPossible: true)
        titles = try await database.fetchAllTracks().map(\.title)
        XCTAssertEqual(Set(titles), ["First", "Second"])
    }

    private func sendTruncatedRawUpload(port: UInt16, pin: String, declaredLength: Int, actualPayload: Data) async -> Int {
        await withCheckedContinuation { continuation in
            let endpoint = NWEndpoint.hostPort(host: .ipv4(.loopback), port: NWEndpoint.Port(rawValue: port)!)
            let conn = NWConnection(to: endpoint, using: .tcp)
            let queue = DispatchQueue(label: "test.truncated.upload")
            final class ResumeOnce: @unchecked Sendable {
                private let lock = NSLock()
                private var done = false
                let cont: CheckedContinuation<Int, Never>
                init(_ cont: CheckedContinuation<Int, Never>) { self.cont = cont }
                func finish(_ code: Int) {
                    lock.lock()
                    defer { lock.unlock() }
                    guard !done else { return }
                    done = true
                    cont.resume(returning: code)
                }
            }
            let once = ResumeOnce(continuation)
            conn.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    let head = "POST /upload?filename=CutOff.flac HTTP/1.1\r\nHost: 127.0.0.1\r\nContent-Type: application/octet-stream\r\nX-SonoKeep-PIN: \(pin)\r\nContent-Length: \(declaredLength)\r\nConnection: close\r\n\r\n"
                    var data = Data(head.utf8)
                    data.append(actualPayload)
                    conn.send(content: data, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { _ in
                        conn.receive(minimumIncompleteLength: 1, maximumLength: 4096) { respData, _, _, _ in
                            let text = respData.map { String(decoding: $0, as: UTF8.self) } ?? ""
                            let firstLine = text.components(separatedBy: "\r\n").first ?? ""
                            let code = firstLine.split(separator: " ").dropFirst().first.flatMap { Int($0) } ?? 0
                            conn.cancel()
                            once.finish(code)
                        }
                    })
                case .failed, .cancelled:
                    once.finish(0)
                default:
                    break
                }
            }
            conn.start(queue: queue)
        }
    }

    @MainActor
    func testSharedReceiptPersistsMixedOutcomesAndRetriesOnlyFailures() async throws {
        let manager = makeManager()
        let wave = shareInboxDirURL.appendingPathComponent("00000001__Shared.wav")
        try writeTaggedWAV(to: wave, frequencyHz: 330, durationSeconds: 0.3,
                           title: "Shared", artist: "Artist", album: "Test", trackNumber: 1, trackTotal: 1)
        try FileManager.default.copyItem(at: wave, to: shareInboxDirURL.appendingPathComponent("00000002__Copy.wav"))
        try Data().write(to: shareInboxDirURL.appendingPathComponent("00000003__Unsupported.wma"))
        try Data("invalid".utf8).write(to: shareInboxDirURL.appendingPathComponent("00000004__Broken.wav"))

        await manager.ingestShareExtensionInbox()
        let receipt = try XCTUnwrap(manager.latestReceipt)
        let rows = try await database.fetchAllTracks()
        XCTAssertEqual(receipt.importedCount, 1)
        XCTAssertEqual(receipt.importedTrackIDs, rows.map(\.id))
        XCTAssertEqual(receipt.duplicateCount, 1)
        XCTAssertEqual(receipt.unsupportedCount, 1)
        XCTAssertEqual(receipt.failedItems.map(\.filename), ["Broken.wav"])
        let relaunched = makeManager()
        XCTAssertEqual(relaunched.latestReceipt, receipt)
        XCTAssertEqual(relaunched.retryableFileCount, 1)
        await relaunched.retryFailedImports()
        XCTAssertEqual(relaunched.latestReceipt?.failedItems.count, 1)
        XCTAssertEqual(relaunched.latestReceipt?.duplicateCount, 0)
    }

    @MainActor
    func testFailedSQLiteInsertKeepsStagedAudioAndRetryDeduplicates() async throws {
        // Fail only writes to tracks. Metadata extraction and database hash lookups still succeed.
        let url = tempRootURL.appendingPathComponent("import.sqlite")
        database = try LibraryDatabase(url: url)
        var handle: OpaquePointer?
        XCTAssertEqual(sqlite3_open(url.path, &handle), SQLITE_OK)
        let connection = try XCTUnwrap(handle)
        defer { sqlite3_close(connection) }
        let sql = "CREATE TRIGGER reject_track BEFORE INSERT ON tracks BEGIN SELECT RAISE(ABORT,'full'); END;"
        XCTAssertEqual(sqlite3_exec(connection, sql, nil, nil, nil), SQLITE_OK)
        let wave = shareInboxDirURL.appendingPathComponent("00000001__Recover.wav")
        try writeTaggedWAV(to: wave, frequencyHz: 400, durationSeconds: 0.3,
                           title: "Recover", artist: "Artist", album: "Test", trackNumber: 1, trackTotal: 1)
        let original = try Data(contentsOf: wave)
        let manager = makeManager()
        await manager.ingestShareExtensionInbox()
        let receipt = try XCTUnwrap(manager.latestReceipt)
        XCTAssertEqual(receipt.importedCount, 0)
        XCTAssertTrue(receipt.importedTrackIDs.isEmpty)
        XCTAssertEqual(receipt.failedItems.count, 1)
        let retained = try XCTUnwrap(receipt.failedItems.first?.stagedFilePath)
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: retained)), original)
        XCTAssertEqual(manager.retryableFileCount, 1)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: musicDirURL.path), [])

        XCTAssertEqual(sqlite3_exec(connection, "DROP TRIGGER reject_track", nil, nil, nil), SQLITE_OK)
        let relaunched = makeManager()
        // The same audio could have arrived independently while the failed copy awaited retry.
        try original.write(to: wave)
        await relaunched.ingestShareExtensionInbox()
        XCTAssertEqual(relaunched.latestReceipt?.importedCount, 1)
        XCTAssertEqual(relaunched.retryableFileCount, 1)
        await relaunched.retryFailedImports()
        XCTAssertEqual(relaunched.latestReceipt?.duplicateCount, 1)
        XCTAssertEqual(relaunched.latestReceipt?.importedCount, 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: retained))
        XCTAssertEqual(relaunched.retryableFileCount, 0)
        let count = try await database.fetchTrackCount()
        XCTAssertEqual(count, 1)
    }

    // MARK: - Test 6: Share Sheet Inbox Ingestion & Apple Music Honest Item Filtering

    @MainActor
    func testSharedFilesWaitWhileTheLibraryCannotBeOpened() async throws {
        let manager = makeManager()
        let shared = shareInboxDirURL.appendingPathComponent("a1b2c3d4__Waiting.wav")
        try writeTaggedWAV(
            to: shared, frequencyHz: 330, durationSeconds: 0.35, title: "Waiting",
            artist: "Share Sender", album: "Shared Inbox", trackNumber: 1, trackTotal: 1
        )
        manager.acceptsSharedFiles = false
        await manager.ingestShareExtensionInbox()
        XCTAssertTrue(FileManager.default.fileExists(atPath: shared.path), "The file waits for the library")

        manager.acceptsSharedFiles = true
        await manager.ingestShareExtensionInbox()
        let tracks = try await database.fetchAllTracks()
        XCTAssertEqual(tracks.map(\.title), ["Waiting"])
    }

    @MainActor
    func testShareInboxIngestionAndAppleMusicFiltering() async throws {
        let manager = makeManager()

        // Stage one supported WAV and one refused WMA in ShareInbox (matching ShareViewController naming)
        let stagedWAV = shareInboxDirURL.appendingPathComponent("a1b2c3d4__Shared Track.wav")
        try writeTaggedWAV(
            to: stagedWAV,
            frequencyHz: 349.23,
            durationSeconds: 0.35,
            title: "Shared Track",
            artist: "Share Sender",
            album: "Shared Inbox",
            trackNumber: 1,
            trackTotal: 1
        )
        let stagedWMA = shareInboxDirURL.appendingPathComponent("e5f6a7b8__Refused.wma")
        try Data([
            0x30, 0x26, 0xB2, 0x75, 0x8E, 0x66, 0xCF, 0x11,
            0xA6, 0xD9, 0x00, 0xAA, 0x00, 0x62, 0xCE, 0x6C
        ]).write(to: stagedWMA)

        await manager.ingestShareExtensionInbox()

        let tracks = try await database.fetchAllTracks()
        XCTAssertEqual(tracks.count, 1)
        XCTAssertEqual(tracks[0].title, "Shared Track")
        XCTAssertEqual(manager.lastRefusalMessage, SupportedMobileFormats.wmaRefusalReason)

        let remainingInboxFiles = try FileManager.default.contentsOfDirectory(atPath: shareInboxDirURL.path)
        XCTAssertTrue(remainingInboxFiles.isEmpty, "ShareInbox must be drained after ingestion")

        // Verify AppleMusicAppImporter honest DRM/cloud/local classification
        let localAssetURL = tempRootURL.appendingPathComponent("local.m4a")
        let candidates: [AppleMusicCandidateDescriptor] = [
            AppleMusicCandidateDescriptor(title: "Local Owned", isCloudItem: false, hasProtectedAsset: false, assetURL: localAssetURL),
            AppleMusicCandidateDescriptor(title: "Apple Music Stream", isCloudItem: true, hasProtectedAsset: false, assetURL: localAssetURL),
            AppleMusicCandidateDescriptor(title: "DRM Purchase", isCloudItem: false, hasProtectedAsset: true, assetURL: localAssetURL),
            AppleMusicCandidateDescriptor(title: "Missing Asset URL", isCloudItem: false, hasProtectedAsset: false, assetURL: nil)
        ]
        let classified = AppleMusicAppImporter.classifyItems(candidates)
        XCTAssertEqual(classified.eligible.count, 1)
        XCTAssertEqual(classified.eligible[0].title, "Local Owned")
        XCTAssertEqual(classified.skippedDRMOrCloud, 3)

        let summaryText = AppleMusicAppImporter.formatSummaryMessage(
            totalInspected: 4,
            imported: 1,
            skippedDRMOrCloud: 3,
            duplicatesSkipped: 0,
            failed: 0
        )
        XCTAssertTrue(summaryText.contains("Imported 1 song"))
        XCTAssertTrue(summaryText.contains("Skipped 3 streaming or DRM-protected items"))
        XCTAssertFalse(summaryText.contains("storage space"))

        let fullText = AppleMusicAppImporter.formatSummaryMessage(
            totalInspected: 9, imported: 1, skippedDRMOrCloud: 0, duplicatesSkipped: 0, failed: 1, ranOutOfSpace: true
        )
        XCTAssertTrue(fullText.contains("There isn't enough storage space available. Free up some space, then try again."))
        XCTAssertTrue(AppleMusicAppImporter.isStorageFull(at: tempRootURL, forBytes: Int64.max / 2))
    }

    // MARK: - Fixture Helper

    private func writeTaggedWAV(
        to url: URL,
        frequencyHz: Double,
        durationSeconds: Double,
        title: String,
        artist: String,
        album: String,
        trackNumber: Int,
        trackTotal: Int
    ) throws {
        let sampleRate = 44_100
        let channels = 2
        let frameCount = Int(Double(sampleRate) * durationSeconds)
        let dataSize = frameCount * channels * 2

        var wav = Data(capacity: 44 + dataSize)
        func u32(_ v: UInt32) { var le = v.littleEndian; wav.append(Data(bytes: &le, count: 4)) }
        func u16(_ v: UInt16) { var le = v.littleEndian; wav.append(Data(bytes: &le, count: 2)) }

        wav.append(contentsOf: "RIFF".utf8)
        u32(UInt32(36 + dataSize))
        wav.append(contentsOf: "WAVE".utf8)
        wav.append(contentsOf: "fmt ".utf8)
        u32(16)
        u16(1)
        u16(UInt16(channels))
        u32(UInt32(sampleRate))
        u32(UInt32(sampleRate * channels * 2))
        u16(UInt16(channels * 2))
        u16(16)
        wav.append(contentsOf: "data".utf8)
        u32(UInt32(dataSize))

        for i in 0..<frameCount {
            let t = Double(i) / Double(sampleRate)
            let sample = sin(2.0 * Double.pi * frequencyHz * t) * 0.25
            var v = Int16((sample * 32_767.0).rounded()).littleEndian
            wav.append(Data(bytes: &v, count: 2))
            wav.append(Data(bytes: &v, count: 2))
        }
        try wav.write(to: url, options: .atomic)

        let track = Track(
            filePath: url.path,
            format: .wav,
            codecName: "WAV PCM",
            sampleRate: sampleRate,
            bitDepth: 16,
            channels: channels,
            durationSeconds: durationSeconds,
            isLossless: true,
            title: title,
            artists: [artist],
            album: album,
            albumArtists: [artist],
            genres: ["Test"],
            trackNumber: trackNumber,
            trackTotal: trackTotal,
            discNumber: 1,
            discTotal: 1,
            year: 2026
        )
        let writer = SafeTagWriter(backupMode: .none)
        _ = try writer.writeTrack(track, artworks: nil, policy: .canWriteTags, operationName: "Test Fixture")
    }

    /// Astra Round 3 Blocker 2 regression: stopping Wi-Fi transfer while `startWiFiTransferServer()` is suspended
    /// must shut down the superseded listener, keep `isWiFiTransferRunning == false`, and never leak a keep-awake token.
    @MainActor
    func testWiFiTransferStopDuringStartupPreventsResurrectionAndIdleTimerLeak() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("SonoKeepWiFiRace-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let manager = MobileImportManager(
            database: nil,
            musicDirectoryURL: tempDir.appendingPathComponent("Music", isDirectory: true),
            artworkCacheDirectoryURL: tempDir.appendingPathComponent("Art", isDirectory: true),
            shareInboxDirectoryURL: tempDir.appendingPathComponent("Inbox", isDirectory: true),
            preferredWiFiPort: 0
        )

        let coordinator = SharedIdleTimerCoordinator()
        let token = UUID()
        var isViewActive = true

        manager.onAfterWiFiServerStartAwaitForTesting = { [weak manager] in
            // Simulate view dismissal calling stop + release while server.start() was awaiting
            isViewActive = false
            coordinator.release(token: token)
            manager?.stopWiFiTransferServer()
        }

        await manager.startWiFiTransferServer()
        manager.onAfterWiFiServerStartAwaitForTesting = nil

        // Mirrors WiFiBrowserTransferView post-await guard
        if isViewActive && manager.isWiFiTransferRunning {
            coordinator.acquire(token: token)
        } else {
            coordinator.release(token: token)
        }

        XCTAssertFalse(manager.isWiFiTransferRunning, "Superseded Wi-Fi startup must not publish running state after stop()")
        XCTAssertNil(manager.wifiTransferURL)
        XCTAssertFalse(coordinator.isKeepingAwake, "Dismissed Wi-Fi transfer must never leak a SharedIdleTimerCoordinator token")

        // Verify multi-consumer ownership: releasing one token while another holds keep-awake stays awake until all release
        let kioskToken = UUID()
        let syncToken = UUID()
        coordinator.acquire(token: kioskToken)
        coordinator.acquire(token: syncToken)
        XCTAssertTrue(coordinator.isKeepingAwake)
        coordinator.release(token: syncToken)
        XCTAssertTrue(coordinator.isKeepingAwake, "Releasing Sync token must keep screen awake while Kiosk still holds its token")
        coordinator.release(token: kioskToken)
        XCTAssertFalse(coordinator.isKeepingAwake, "Releasing the final token restores idle timer state")

        // Round 4 regression: Calling stop() while NWListener is pending pre-readiness cancels the in-flight listener,
        // resumes the continuation with CancellationError, and bypasses ephemeral-port retry completely.
        let preReadyServer = WiFiBrowserTransferServer(
            stagingDirectory: tempDir.appendingPathComponent("PreReadyStaging", isDirectory: true),
            onFileReceived: { _, _ in .imported(title: "Unused", artist: "Unused") }
        )
        final class AttemptCounter: @unchecked Sendable {
            private let lock = NSLock()
            private var value = 0
            func increment() -> Int { lock.withLock { value += 1; return value } }
            var current: Int { lock.withLock { value } }
        }
        let attempts = AttemptCounter()
        preReadyServer.onBeforeListenerStartForTesting = { [weak preReadyServer] in
            _ = attempts.increment()
            preReadyServer?.stop()
        }
        do {
            _ = try await preReadyServer.start(preferredPort: WiFiBrowserTransferServer.defaultPort)
            XCTFail("Pre-readiness stop() must cancel start(preferredPort:) with CancellationError")
        } catch is CancellationError {
            // Expected cancellation without hanging or retrying ephemeral port
        }
        XCTAssertEqual(attempts.current, 1, "Pre-readiness cancellation must bypass ephemeral-port fallback retry")
        XCTAssertFalse(preReadyServer.isRunning)
        XCTAssertNil(preReadyServer.listeningPort)

        // Round 5/6/Wave K N1 regression: Actor-isolated ReplacementCoordinator creates AND stores
        // the replacement Task in a single uninterruptible turn (zero intervening suspension before publication),
        // releases the async barrier on both registration and startup failure, joins replacement before clearing the
        // lock-guarded hook, and guarantees teardown via defer.
        actor AsyncBarrier {
            private var signalled = false
            private var waiters: [CheckedContinuation<Void, Never>] = []
            func wait() async {
                if signalled { return }
                await withCheckedContinuation { continuation in
                    waiters.append(continuation)
                }
            }
            func signal() {
                signalled = true
                let pending = waiters
                waiters.removeAll()
                for c in pending { c.resume() }
            }
        }
        actor ReplacementCoordinator {
            private var task: Task<WiFiBrowserTransferServer.StartInfo, Error>?
            func launchIfNeeded(server: WiFiBrowserTransferServer, barrier: AsyncBarrier) {
                guard task == nil else { return }
                // Task creation and storage execute atomically inside this actor turn before any suspension.
                task = Task { [weak server] () throws -> WiFiBrowserTransferServer.StartInfo in
                    defer { Task { await barrier.signal() } }
                    guard let server else { throw CancellationError() }
                    return try await server.start(preferredPort: 0)
                }
            }
            func load() -> Task<WiFiBrowserTransferServer.StartInfo, Error>? { task }
        }

        let raceServer = WiFiBrowserTransferServer(
            stagingDirectory: tempDir.appendingPathComponent("RaceStaging", isDirectory: true),
            onFileReceived: { _, _ in .imported(title: "Unused", artist: "Unused") }
        )
        defer {
            raceServer.stop()
            raceServer.onBeforeListenerStartAsyncForTesting = nil
        }

        let replacementCoordinator = ReplacementCoordinator()
        let replacementRegistered = AsyncBarrier()
        let hookAttempts = AttemptCounter()
        raceServer.onBeforeListenerStartAsyncForTesting = { [weak raceServer] in
            let count = hookAttempts.increment()
            if count == 1 {
                if let raceServer {
                    await replacementCoordinator.launchIfNeeded(server: raceServer, barrier: replacementRegistered)
                }
                await replacementRegistered.wait()
            } else if count == 2 {
                // Attempt 2 has already run teardownAndBumpEpoch() and cancelled attempt 1's pending gate.
                await replacementRegistered.signal()
            }
        }
        do {
            _ = try await raceServer.start(preferredPort: WiFiBrowserTransferServer.defaultPort)
            XCTFail("Attempt 1 superseded by concurrent replacement start() must throw CancellationError")
        } catch is CancellationError {
            // Expected cancellation of superseded attempt 1
        }
        let replacementTask = await replacementCoordinator.load()
        let unwrappedReplacement = try XCTUnwrap(replacementTask)
        let replacementInfo = try await unwrappedReplacement.value
        raceServer.onBeforeListenerStartAsyncForTesting = nil
        XCTAssertGreaterThan(replacementInfo.port, 0)
        XCTAssertEqual(replacementInfo.port, raceServer.listeningPort, "Replacement start must own the active listeningPort")
        XCTAssertTrue(raceServer.isRunning)
        raceServer.stop()
        XCTAssertFalse(raceServer.isRunning)
        XCTAssertNil(raceServer.listeningPort)
    }
}

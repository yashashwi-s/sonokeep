import XCTest
import SonoKeepAudio
import SonoKeepCore
import SonoKeepMetadata
@testable import SonoKeep

final class MobileWaveLTests: XCTestCase {
    private var tempRootURL: URL!
    private var musicDirURL: URL!
    private var artworkCacheDirURL: URL!
    private var shareInboxDirURL: URL!
    private var bookmarksFileURL: URL!
    private var database: LibraryDatabase!

    override func setUpWithError() throws {
        try super.setUpWithError()
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("SonoKeepMobileWaveLTests-\(UUID().uuidString)", isDirectory: true)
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

    // MARK: - 1. Upgraded 3-Album Sample Library & Backward Compatibility

    @MainActor
    func testUpgradedSampleMusicLibraryProducesThreeAlbumsAndMatchedRemaster() async throws {
        // Legacy generateAlbum(in:) stays 100% backward-compatible
        let singleAlbumDir = tempRootURL.appendingPathComponent("SingleLegacy", isDirectory: true)
        try FileManager.default.createDirectory(at: singleAlbumDir, withIntermediateDirectories: true)
        let legacyAlbum = try SampleMusicGenerator().generateAlbum(in: singleAlbumDir)
        XCTAssertEqual(legacyAlbum.audioFileURLs.count, 4)
        XCTAssertEqual(legacyAlbum.lyricsFileURLs.count, 4)
        XCTAssertFalse(legacyAlbum.artworkData.isEmpty)

        // Full 3-album library via MobileImportManager
        let manager = MobileImportManager(
            database: database,
            musicDirectoryURL: musicDirURL,
            artworkCacheDirectoryURL: artworkCacheDirURL,
            shareInboxDirectoryURL: shareInboxDirURL,
            linkedFoldersStore: LinkedFoldersStore(storageURL: bookmarksFileURL),
            preferredWiFiPort: 0
        )

        await manager.importSampleMusic()

        let summaries = try await database.fetchAllTracks()
        XCTAssertEqual(summaries.count, 7, "Expected 7 tracks across 3 compact lossless sample albums")

        var tracks: [Track] = []
        for s in summaries {
            if let full = try await database.fetchTrack(id: s.id) {
                tracks.append(full)
            }
        }

        let quietHarbor = tracks.filter { $0.album == SampleMusicGenerator.albumTitle }
        let remaster = tracks.filter { $0.album == SampleMusicGenerator.remasterAlbumTitle }
        let classical = tracks.filter { $0.album == SampleMusicGenerator.classicalAlbumTitle }

        XCTAssertEqual(quietHarbor.count, 4)
        XCTAssertEqual(remaster.count, 1)
        XCTAssertEqual(classical.count, 2)

        // Classical album carries Composer, Work, Movement, and Conductor metadata
        for movement in classical {
            XCTAssertTrue(movement.composers.contains(SampleMusicGenerator.classicalComposer))
            XCTAssertEqual(movement.work, SampleMusicGenerator.classicalWork)
            XCTAssertNotNil(movement.movement)
            XCTAssertTrue(movement.conductors.contains(SampleMusicGenerator.classicalConductor))
        }

        // EditionMatcher matches original Track 1 ("Morning Light") with the 2026 Loud Remaster
        let originalMorning = try XCTUnwrap(quietHarbor.first { $0.title == "Morning Light" })
        let remasterMorning = try XCTUnwrap(remaster.first)
        let candidates = EditionMatcher.findCandidates(for: originalMorning, in: tracks)
        XCTAssertTrue(candidates.contains(where: { $0.track.id == remasterMorning.id }))

        // Real MasterFingerprint diff confirms louder remaster with lower DR
        let analyzer = MasterFingerprintAnalyzer()
        let fpOrig = try await analyzer.analyze(track: originalMorning)
        let fpRemaster = try await analyzer.analyze(track: remasterMorning)
        let diff = EditionDiff.compute(editionA: fpOrig, editionB: fpRemaster)
        XCTAssertGreaterThan(diff.deltaIntegratedLU, 2.0, "Remaster should be measurably louder than original")
        XCTAssertLessThan(diff.deltaDynamicRangeDR, 0.0, "Soft-limited remaster should have lower dynamic range")
    }

    // MARK: - 2. Album Session Controller: Lock/Restore State & Heard in Full Persistence

    @MainActor
    func testAlbumSessionControllerLocksRestoresPlaybackStateAndPersistsHeardInFull() async throws {
        let defaultsSuiteName = "audio.sonokeep.tests.wavel.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: defaultsSuiteName))
        defer { defaults.removePersistentDomain(forName: defaultsSuiteName) }

        let generated = try SampleMusicGenerator().generateAlbum(in: musicDirURL)
        let tracks = generated.audioFileURLs.enumerated().map { idx, url in
            Track(
                filePath: url.path,
                format: .wav,
                sampleRate: 44_100,
                bitDepth: 16,
                channels: 2,
                durationSeconds: 6.0,
                isLossless: true,
                title: "Movement \(idx + 1)",
                artists: [SampleMusicGenerator.albumArtist],
                album: SampleMusicGenerator.albumTitle,
                albumArtists: [SampleMusicGenerator.albumArtist],
                trackNumber: idx + 1,
                trackTotal: generated.audioFileURLs.count,
                discNumber: 1,
                discTotal: 1
            )
        }
        try await database.upsertTracks(tracks)

        let playback = MobilePlaybackController(
            database: database,
            musicDirectoryURL: musicDirURL,
            userDefaults: defaults,
            enableSystemIntegration: false
        )

        // Configure distinct non-default pre-session options
        playback.crossfadeEnabled = true
        playback.transitionSettings.skipSilenceEnabled = true
        playback.repeatMode = .all

        let start = Date()
        let albumKey = AlbumGrouper.canonicalAlbumKey(for: tracks[0])
        await playback.albumSessionController.startSession(
            albumKey: albumKey,
            albumTitle: SampleMusicGenerator.albumTitle,
            albumArtist: SampleMusicGenerator.albumArtist,
            tracks: tracks,
            medium: .vinylLP12,
            playback: playback,
            now: start
        )

        // Options MUST be locked off while session is active
        XCTAssertTrue(playback.albumSessionController.isSessionActive)
        XCTAssertFalse(playback.isShuffleEnabled)
        XCTAssertFalse(playback.crossfadeEnabled)
        XCTAssertFalse(playback.transitionSettings.skipSilenceEnabled)
        XCTAssertEqual(playback.repeatMode, .off)
        XCTAssertNotNil(playback.albumSessionController.sessionSideLabel)
        XCTAssertNotNil(playback.albumSessionController.sideRemainingSeconds)

        // Walk through every track with contiguous forward ticks (delta <= 6s) reaching >= 90% in album order
        // The session really plays. Paused, it adds no ticks of its own, and the clock goes on from now.
        playback.pausePlayback()
        var cursor = Date().addingTimeInterval(1)
        let tickPositions: [Double] = [1.0, 2.0, 3.0, 4.0, 5.0, 5.6]
        for track in tracks {
            playback.albumSessionController.handleTrackStarted(track, telemetry: playback.telemetry, at: cursor)
            var previousPosition = 0.0
            for position in tickPositions {
                cursor = cursor.addingTimeInterval(position - previousPosition)
                playback.albumSessionController.handleProgress(
                    trackID: track.id,
                    positionSeconds: position,
                    durationSeconds: 6.0,
                    at: cursor
                )
                previousPosition = position
            }
        }

        let completedRecord = await playback.albumSessionController.endSession(playback: playback, at: cursor)
        let record = try XCTUnwrap(completedRecord)
        XCTAssertTrue(record.heardInFull)
        XCTAssertEqual(record.tracksHeard, tracks.count)
        XCTAssertEqual(record.skipped, 0)

        // Exact prior playback options MUST be restored on exit
        XCTAssertFalse(playback.albumSessionController.isSessionActive)
        XCTAssertTrue(playback.crossfadeEnabled)
        XCTAssertTrue(playback.transitionSettings.skipSilenceEnabled)
        XCTAssertEqual(playback.repeatMode, .all)

        // Persisted in SQLite album_sessions ledger
        let calendar = Calendar(identifier: .gregorian)
        let year = calendar.component(.year, from: start)
        let persisted = try await database.fetchAlbumSessions(year: year, heardInFullOnly: true, calendar: calendar)
        XCTAssertEqual(persisted.count, 1)
        XCTAssertEqual(persisted.first?.id, record.id)
        let count = try await database.fetchHeardInFullCount(year: year, calendar: calendar)
        XCTAssertEqual(count, 1)
    }

    // MARK: - 3. Live Activity ContentState JSON Size (< 4 KB) & Backward Compatibility

    func testLiveActivityContentStateWithSessionSideStaysUnder4KBAndDecodesBackwardCompatibly() throws {
        #if canImport(ActivityKit)
        if #available(iOS 16.2, *) {
            let now = Date(timeIntervalSince1970: 1_767_225_600)
            let state = SonoKeepPlaybackAttributes.ContentState(
                trackTitle: "Morning Light",
                artistName: "SonoKeep Studio Ensemble",
                albumName: "Quiet Harbor",
                formatBadge: "FLAC 24/96",
                isPlaying: true,
                isLoved: true,
                progress: 0.42,
                elapsedSeconds: 120,
                durationSeconds: 285,
                playbackRate: 1.0,
                trackStartDate: now.addingTimeInterval(-120),
                trackEndDate: now.addingTimeInterval(165),
                artworkFilePath: "/var/mobile/Containers/Shared/AppGroup/thumb_0123456789abcdef.jpg",
                hideTrackTitleOnLockScreen: false,
                accentRawValue: "terracotta",
                sessionSideLabel: "Side A · 3 of 6",
                sideRemainingSeconds: 842
            )

            let encoded = try JSONEncoder().encode(state)
            XCTAssertLessThan(encoded.count, 4_096, "ActivityKit ContentState JSON must remain strictly under 4 KB")

            let decoded = try JSONDecoder().decode(SonoKeepPlaybackAttributes.ContentState.self, from: encoded)
            XCTAssertEqual(decoded, state)
            XCTAssertEqual(decoded.sessionSideLabel, "Side A · 3 of 6")
            XCTAssertEqual(decoded.sideRemainingSeconds, 842)
            XCTAssertEqual(decoded.formattedSessionLine, "Side A · 3 of 6 · 14:02 left")

            // Privacy mode suppresses session line on Lock Screen
            var privateState = state
            privateState.hideTrackTitleOnLockScreen = true
            XCTAssertNil(privateState.formattedSessionLine)

            // Backward compatibility: legacy JSON missing Wave L3 fields decodes cleanly
            let legacyJSON = """
            {
                "trackTitle": "Glass Water",
                "artistName": "SonoKeep Studio Ensemble",
                "albumName": "Quiet Harbor",
                "formatBadge": "WAV 16/44.1",
                "isPlaying": false,
                "isLoved": false,
                "progress": 0.5,
                "elapsedSeconds": 3.0,
                "durationSeconds": 6.0,
                "playbackRate": 1.0,
                "hideTrackTitleOnLockScreen": false,
                "accentRawValue": "system"
            }
            """
            let legacyDecoded = try JSONDecoder().decode(
                SonoKeepPlaybackAttributes.ContentState.self,
                from: Data(legacyJSON.utf8)
            )
            XCTAssertEqual(legacyDecoded.trackTitle, "Glass Water")
            XCTAssertNil(legacyDecoded.sessionSideLabel)
            XCTAssertNil(legacyDecoded.sideRemainingSeconds)
            XCTAssertNil(legacyDecoded.formattedSessionLine)
        }
        #endif
    }

    // MARK: - 4. Offline Discogs CSV Import & PhysicalShelfExporter Round-Trip

    func testOfflineDiscogsCSVImportAndPhysicalShelfExporterRoundTrip() async throws {
        let localTrack = Track(
            filePath: "/music/Nocturnes/01.wav",
            format: .wav,
            sampleRate: 44_100,
            bitDepth: 16,
            durationSeconds: 210,
            isLossless: true,
            title: "I. Andante molto",
            artists: ["SonoKeep Chamber Players"],
            album: "Nocturnes & Preludes",
            albumArtists: ["Clara Schumann"],
            trackNumber: 1,
            barcode: "0001234567890",
            catalogNumber: "SK-002",
            recordLabel: "SonoKeep Chamber"
        )
        try await database.upsertTrack(localTrack)

        let discogsCSV = """
        Catalog#,Artist,Title,Label,Format,Rating,Released,release_id,CollectionFolder,Date Added,Collection Media Condition,Collection Sleeve Condition,Collection Notes,Barcode,Country,Matrix / Runout
        SK-002,"Clara Schumann","Nocturnes & Preludes","SonoKeep Chamber","2xLP, Album, 180g",5,1853,991001,Classical,2026-02-14 10:00:00,"Near Mint (NM or M-)","Very Good Plus (VG+)","First press, dead quiet",0001234567890,Germany,"SK-002-A1; SK-002-B1"
        ECM 1064,"Keith Jarrett","The Köln Concert",ECM,"2xLP, Album, RE",5,1975,882002,Jazz,2026-03-01 12:30:00,"Very Good Plus (VG+)","Very Good (VG)","Gatefold sleeve",,Germany,"ST-ECM-1064-A"
        """

        let imported = try DiscogsCollectionCSVImporter.importCollection(
            csvText: discogsCSV,
            libraryTracks: [localTrack]
        )
        XCTAssertEqual(imported.editions.count, 2)
        XCTAssertEqual(imported.matches.count, 1)
        XCTAssertEqual(imported.matches.first?.method, .barcode)
        XCTAssertEqual(imported.unmatchedEditionIDs.count, 1)

        // Persist into SQLite and read back
        try await database.upsertPhysicalEditions(imported.editions)
        let groupedLinks = Dictionary(grouping: imported.links, by: \.editionID)
        for edition in imported.editions {
            try await database.setPhysicalEditionLinks(editionID: edition.id, links: groupedLinks[edition.id] ?? [])
        }
        let storedEditions = try await database.fetchAllPhysicalEditions()
        XCTAssertEqual(storedEditions.count, 2)

        var storedLinks: [PhysicalEditionLink] = []
        for edition in storedEditions {
            storedLinks.append(contentsOf: try await database.fetchPhysicalEditionLinks(editionID: edition.id))
        }
        XCTAssertEqual(storedLinks.count, 1)

        // CSV round-trip
        let exportedCSV = PhysicalShelfExporter.exportCSV(editions: storedEditions, links: storedLinks)
        let csvArchive = try PhysicalShelfExporter.importCSV(exportedCSV)
        XCTAssertEqual(csvArchive.editions.count, storedEditions.count)
        XCTAssertEqual(csvArchive.links.count, storedLinks.count)
        let firstImported = try XCTUnwrap(csvArchive.editions.first(where: { $0.catalogNumber == "SK-002" }))
        XCTAssertEqual(firstImported.format, .lp12)
        XCTAssertEqual(firstImported.mediaGrade, .nearMint)
        XCTAssertEqual(firstImported.sleeveGrade, .veryGoodPlus)
        XCTAssertEqual(firstImported.matrixRunout, ["SK-002-A1", "SK-002-B1"])

        // JSON round-trip
        let exportedJSON = try PhysicalShelfExporter.exportJSON(editions: storedEditions, links: storedLinks)
        let jsonArchive = try PhysicalShelfExporter.importJSON(exportedJSON)
        XCTAssertEqual(jsonArchive.editions, storedEditions)
        XCTAssertEqual(jsonArchive.links, storedLinks)
    }

    // MARK: - 5. Wave L Audit Regressions (Harmonic Flow Duplicates + Energy + Undo/Redo)

    @MainActor
    func testHarmonicFlowPreservesDuplicateOccurrencesHydratesEnergyAndSupportsUndoRedo() async throws {
        let defaultsSuiteName = "audio.sonokeep.tests.wavel.flow.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: defaultsSuiteName))
        defer { defaults.removePersistentDomain(forName: defaultsSuiteName) }

        let generated = try SampleMusicGenerator().generateAlbum(in: musicDirURL)
        let trackA = Track(
            filePath: generated.audioFileURLs[0].path,
            format: .wav,
            sampleRate: 44_100,
            bitDepth: 16,
            channels: 2,
            durationSeconds: 6.0,
            isLossless: true,
            title: "Track A (Low Energy)",
            artists: ["SonoKeep Ensemble"],
            album: "Flow Set"
        )
        let trackB = Track(
            filePath: generated.audioFileURLs[1].path,
            format: .wav,
            sampleRate: 44_100,
            bitDepth: 16,
            channels: 2,
            durationSeconds: 6.0,
            isLossless: true,
            title: "Track B (High Energy)",
            artists: ["SonoKeep Ensemble"],
            album: "Flow Set"
        )
        let trackC = Track(
            filePath: generated.audioFileURLs[2].path,
            format: .wav,
            sampleRate: 44_100,
            bitDepth: 16,
            channels: 2,
            durationSeconds: 6.0,
            isLossless: true,
            title: "Track C (Mid Energy)",
            artists: ["SonoKeep Ensemble"],
            album: "Flow Set"
        )
        try await database.upsertTracks([trackA, trackB, trackC])

        // Identical key & BPM so hydrated sonic_features.energy drives Rise ordering deterministically
        let key8A = HarmonicKey(camelotNumber: 8, isMajor: false)
        try await database.upsertHarmonicAnalyses([
            TrackHarmonicAnalysis(trackID: trackA.id, key: key8A, confidence: 0.95, bpm: 120, bpmConfidence: 0.95),
            TrackHarmonicAnalysis(trackID: trackB.id, key: key8A, confidence: 0.95, bpm: 120, bpmConfidence: 0.95),
            TrackHarmonicAnalysis(trackID: trackC.id, key: key8A, confidence: 0.95, bpm: 120, bpmConfidence: 0.95)
        ])
        try await database.upsertSonicFeatures(SonicFeaturesRecord(trackID: trackA.id, vector: Data([0x01]), bpm: 120, energy: 0.10))
        try await database.upsertSonicFeatures(SonicFeaturesRecord(trackID: trackB.id, vector: Data([0x02]), bpm: 120, energy: 0.95))
        try await database.upsertSonicFeatures(SonicFeaturesRecord(trackID: trackC.id, vector: Data([0x03]), bpm: 120, energy: 0.40))

        let playback = MobilePlaybackController(
            database: database,
            musicDirectoryURL: musicDirURL,
            userDefaults: defaults,
            enableSystemIntegration: false
        )
        defer { playback.stopPlayback() }

        // Queue contains duplicate occurrence [A, B, B, C]
        let initialQueue = [trackA, trackB, trackB, trackC]
        await playback.play(tracks: initialQueue, startingAt: 0)
        XCTAssertEqual(playback.queue.map(\.id), [trackA.id, trackB.id, trackB.id, trackC.id])

        // Arrange by Flow (Rise) off-MainActor using real sonic_features.energy & orderedIndices
        let arranged = await playback.arrangeUpcomingByFlow(shape: .rise)
        XCTAssertTrue(arranged)
        XCTAssertEqual(playback.queue.count, 4, "Duplicate occurrence of B must never be dropped")
        XCTAssertEqual(playback.queue.filter { $0.id == trackB.id }.count, 2)
        XCTAssertEqual(
            playback.queue.map(\.id),
            [trackA.id, trackC.id, trackB.id, trackB.id],
            "Hydrated sonic_features.energy should order mid-energy C before high-energy B occurrences on Rise"
        )

        // Undo restores exact original [A, B, B, C] and enables Redo
        XCTAssertTrue(playback.canUndoQueueMutation)
        XCTAssertFalse(playback.canRedoQueueMutation)
        playback.undoLastQueueMutation()
        XCTAssertEqual(playback.queue.map(\.id), [trackA.id, trackB.id, trackB.id, trackC.id])
        XCTAssertTrue(playback.canRedoQueueMutation)

        // Redo reapplies exact [A, C, B, B]
        playback.redoLastQueueMutation()
        XCTAssertEqual(playback.queue.map(\.id), [trackA.id, trackC.id, trackB.id, trackB.id])
        XCTAssertTrue(playback.canUndoQueueMutation)
        XCTAssertFalse(playback.canRedoQueueMutation)
    }

    // MARK: - 6. Wave L Audit Regression: Physical Edition Edit Preserves Links

    func testEditingExistingPhysicalEditionPreservesPersistedLinksUnlessExplicitlyRematched() async throws {
        let track1 = Track(filePath: "/music/Test/01.flac", format: .flac, durationSeconds: 180, title: "Side A1", artists: ["Artist"], album: "Edition")
        let track2 = Track(filePath: "/music/Test/02.flac", format: .flac, durationSeconds: 190, title: "Side B1", artists: ["Artist"], album: "Edition")
        let track3 = Track(filePath: "/music/Test/03.flac", format: .flac, durationSeconds: 200, title: "Bonus", artists: ["Artist"], album: "Edition")
        try await database.upsertTracks([track1, track2, track3])

        let originalCreated = Date(timeIntervalSince1970: 1_750_000_000)
        let link1Date = Date(timeIntervalSince1970: 1_750_001_000)
        let link2Date = Date(timeIntervalSince1970: 1_750_002_000)

        var edition = PhysicalEdition(
            albumKey: AlbumGrouper.canonicalAlbumKey(for: track1),
            artist: "Artist",
            title: "Edition",
            format: .lp12,
            catalogNumber: "CAT-001",
            mediaGrade: .veryGoodPlus,
            notes: "Original press",
            createdAt: originalCreated,
            updatedAt: originalCreated
        )
        let link1 = PhysicalEditionLink(editionID: edition.id, trackID: track1.id, role: .needleDrop, createdAt: link1Date)
        let link2 = PhysicalEditionLink(editionID: edition.id, trackID: track2.id, role: .discRip, createdAt: link2Date)

        try await database.upsertPhysicalEdition(edition)
        try await database.setPhysicalEditionLinks(editionID: edition.id, links: [link1, link2])

        // Edit metadata ONLY without explicitly modifying links (simulating empty initial matchedTrackIDs on edit)
        edition.notes = "Ultrasonically cleaned"
        edition.storageLocation = "Shelf A2"
        edition.updatedAt = Date(timeIntervalSince1970: 1_760_000_000)
        _ = try await PhysicalEditionEditorSheet.saveEditedEdition(
            edition,
            isEditingExisting: true,
            matchedTrackIDs: [],
            didExplicitlyModifyLinks: false,
            database: database
        )

        let afterMetadataEdit = try await database.fetchPhysicalEditionLinks(editionID: edition.id)
        let afterMap = Dictionary(uniqueKeysWithValues: afterMetadataEdit.map { ($0.trackID, $0) })
        XCTAssertEqual(afterMetadataEdit.count, 2, "Metadata edit must preserve all existing links")
        XCTAssertEqual(afterMap[track1.id]?.role, .needleDrop)
        XCTAssertEqual(afterMap[track1.id]?.createdAt.timeIntervalSince1970 ?? 0, link1Date.timeIntervalSince1970, accuracy: 0.001)
        XCTAssertEqual(afterMap[track2.id]?.role, .discRip)
        XCTAssertEqual(afterMap[track2.id]?.createdAt.timeIntervalSince1970 ?? 0, link2Date.timeIntervalSince1970, accuracy: 0.001)

        // Explicitly rematch to [track1, track3]: track1 keeps role & timestamp, track3 is added, track2 is removed
        let rematchNow = Date(timeIntervalSince1970: 1_765_000_000)
        _ = try await PhysicalEditionEditorSheet.saveEditedEdition(
            edition,
            isEditingExisting: true,
            matchedTrackIDs: [track1.id, track3.id],
            didExplicitlyModifyLinks: true,
            database: database,
            now: rematchNow
        )

        let afterRematch = try await database.fetchPhysicalEditionLinks(editionID: edition.id)
        let rematchMap = Dictionary(uniqueKeysWithValues: afterRematch.map { ($0.trackID, $0) })
        XCTAssertEqual(afterRematch.count, 2)
        XCTAssertEqual(rematchMap[track1.id]?.role, .needleDrop, "Still-linked track must keep its original role")
        XCTAssertEqual(rematchMap[track1.id]?.createdAt.timeIntervalSince1970 ?? 0, link1Date.timeIntervalSince1970, accuracy: 0.001)
        XCTAssertNil(rematchMap[track2.id], "Unmatched track should be removed on explicit rematch")
        XCTAssertEqual(rematchMap[track3.id]?.role, .matchedRelease)
        XCTAssertEqual(rematchMap[track3.id]?.createdAt.timeIntervalSince1970 ?? 0, rematchNow.timeIntervalSince1970, accuracy: 0.001)
    }

    // MARK: - 7. Wave L Audit Regression: Live Activity Strict < 4 KB Unicode Budget & Side Countdown

    @MainActor
    func testLiveActivityBoundedContentStateTruncatesLongUnicodeUnder4KBAndSetsSideEndDate() throws {
        #if canImport(ActivityKit) && !os(macOS)
        if #available(iOS 16.2, *) {
            let now = Date(timeIntervalSince1970: 1_767_225_600)
            let longTitle = String(repeating: "音楽🎵", count: 400)       // 800 chars, ~4,000 UTF-8 bytes
            let longArtist = String(repeating: "演奏家🎹", count: 350)    // 1,400 chars, ~4,550 UTF-8 bytes
            let longAlbum = String(repeating: "交響曲🎻", count: 350)     // 1,400 chars, ~4,550 UTF-8 bytes
            let longSideLabel = "Side A · 1 of 4 · " + String(repeating: "盤面💿", count: 250)

            let longTrack = Track(
                filePath: "/music/unicode.flac",
                format: .flac,
                sampleRate: 96_000,
                bitDepth: 24,
                durationSeconds: 300,
                isLossless: true,
                title: longTitle,
                artists: [longArtist],
                album: longAlbum
            )

            let playingPayload = MobileLiveActivityCoordinator.makeContentState(
                track: longTrack,
                isPlaying: true,
                elapsedSeconds: 45,
                durationSeconds: 300,
                formatBadge: "FLAC 24/96",
                accentRawValue: "terracotta",
                artworkFilePath: "/var/mobile/Containers/Shared/AppGroup/thumb_abcdef0123456789.jpg",
                playbackRate: 1.0,
                isLoved: true,
                hideTrackTitleOnLockScreen: false,
                sessionSideLabel: longSideLabel,
                sideRemainingSeconds: 720,
                now: now
            )

            let encodedPlaying = try JSONEncoder().encode(playingPayload.state)
            XCTAssertLessThanOrEqual(
                encodedPlaying.count,
                MobileLiveActivityCoordinator.maxEncodedJSONBytes,
                "Live Activity ContentState JSON must fit strictly within <= 3,200 bytes"
            )
            XCTAssertLessThan(encodedPlaying.count, 4_096, "Must stay strictly under ActivityKit's 4 KB cap")

            // Verify clean UTF-8 / JSON round-trip and OS-driven sideEndDate while playing
            let decodedPlaying = try JSONDecoder().decode(
                SonoKeepPlaybackAttributes.ContentState.self,
                from: encodedPlaying
            )
            XCTAssertEqual(decodedPlaying, playingPayload.state)
            let sideEnd = try XCTUnwrap(decodedPlaying.sideEndDate)
            XCTAssertEqual(sideEnd.timeIntervalSince(now), 720.0, accuracy: 0.5)
            XCTAssertFalse(decodedPlaying.trackTitle.isEmpty)
            XCTAssertFalse(decodedPlaying.artistName.isEmpty)

            // Direct boundedContentState helper call on an oversized ContentState
            let oversized = SonoKeepPlaybackAttributes.ContentState(
                trackTitle: longTitle,
                artistName: longArtist,
                albumName: longAlbum,
                formatBadge: "ALAC 24/192",
                isPlaying: false,
                progress: 0.25,
                elapsedSeconds: 75,
                durationSeconds: 300,
                accentRawValue: "system",
                sessionSideLabel: longSideLabel,
                sideRemainingSeconds: 720,
                sideEndDate: nil
            )
            let bounded = MobileLiveActivityCoordinator.boundedContentState(oversized)
            let encodedBounded = try JSONEncoder().encode(bounded)
            XCTAssertLessThanOrEqual(encodedBounded.count, 3_200)
            XCTAssertLessThan(encodedBounded.count, 4_096)

            // Abnormally long accentRawValue must ALWAYS be clamped to "system" even when total JSON is under cap
            let shortWithHugeAccent = SonoKeepPlaybackAttributes.ContentState(
                trackTitle: "Short",
                artistName: "Artist",
                albumName: "Album",
                formatBadge: "FLAC",
                isPlaying: true,
                progress: 0.1,
                elapsedSeconds: 10,
                durationSeconds: 100,
                accentRawValue: String(repeating: "a", count: 1_500)
            )
            let boundedAccent = MobileLiveActivityCoordinator.boundedContentState(shortWithHugeAccent)
            XCTAssertEqual(boundedAccent.accentRawValue, "system")

            // Paused state leaves sideEndDate nil and keeps sideRemainingSeconds for paused fallback
            let pausedPayload = MobileLiveActivityCoordinator.makeContentState(
                track: longTrack,
                isPlaying: false,
                elapsedSeconds: 45,
                durationSeconds: 300,
                formatBadge: "FLAC 24/96",
                accentRawValue: "terracotta",
                sessionSideLabel: "Side A · 1 of 4",
                sideRemainingSeconds: 720,
                now: now
            )
            XCTAssertNil(pausedPayload.state.sideEndDate)
            XCTAssertEqual(pausedPayload.state.sideRemainingSeconds, 720)
        }
        #endif
    }

    // MARK: - 8. Wave L Audit Regression: Private Audition Restores Pre-Audition Context

    @MainActor
    func testPrivateAuditionCapturesAndRestoresOriginalPlaybackContext() async throws {
        let defaultsSuiteName = "audio.sonokeep.tests.wavel.audition.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: defaultsSuiteName))
        defer { defaults.removePersistentDomain(forName: defaultsSuiteName) }

        let generated = try SampleMusicGenerator().generateAlbum(in: musicDirURL)
        let track0 = Track(
            filePath: generated.audioFileURLs[0].path,
            format: .wav,
            sampleRate: 44_100,
            bitDepth: 16,
            channels: 2,
            durationSeconds: 6.0,
            isLossless: true,
            title: "Original Song",
            artists: ["SonoKeep Studio Ensemble"],
            album: "Quiet Harbor"
        )
        let track1 = Track(
            filePath: generated.audioFileURLs[1].path,
            format: .wav,
            sampleRate: 44_100,
            bitDepth: 16,
            channels: 2,
            durationSeconds: 6.0,
            isLossless: true,
            title: "Audition Candidate",
            artists: ["SonoKeep Studio Ensemble"],
            album: "Quiet Harbor"
        )
        try await database.upsertTracks([track0, track1])

        let playback = MobilePlaybackController(
            database: database,
            musicDirectoryURL: musicDirURL,
            userDefaults: defaults,
            enableSystemIntegration: false
        )
        defer { playback.stopPlayback() }

        await playback.play(tracks: [track0, track1], startingAt: 0)
        playback.seek(to: 1.5)

        // Outer Edition Compare audition captures original track, position, and queue
        let compareToken = playback.beginPrivateAudition()
        XCTAssertTrue(playback.hasCapturedAuditionSnapshot)
        XCTAssertEqual(playback.capturedAuditionSnapshot?.track?.id, track0.id)

        try await playback.engine.play(
            track: track1,
            nextTrack: nil,
            startAtSeconds: 0.25,
            startPaused: false,
            privateAudition: true,
            auditionGainTrimDb: -4.5
        )
        XCTAssertTrue(playback.engine.isPrivateAuditionActive)
        XCTAssertEqual(playback.engine.auditionGainTrimDb, -4.5, accuracy: 0.01)

        // Plugging in another output during the test: its own equalizer and trim apply, and the old output keeps its trim
        playback.handleRouteChange(kind: .speaker, name: "Trim Test Speaker")
        playback.fineDigitalTrimDb = -6
        playback.handleRouteChange(kind: .usbDAC, name: "Trim Test DAC")
        XCTAssertEqual(playback.telemetry.outputRouteName, "Trim Test DAC")
        XCTAssertEqual(playback.engine.fineDigitalTrimDb, 0, accuracy: 0.001)
        playback.handleRouteChange(kind: .speaker, name: "Trim Test Speaker")
        XCTAssertEqual(playback.engine.fineDigitalTrimDb, -6, accuracy: 0.001)

        // Nested Blind ABX audition shares the outer snapshot without clobbering it
        let abxToken = playback.beginPrivateAudition()
        await playback.endPrivateAudition(token: abxToken)
        XCTAssertTrue(playback.hasCapturedAuditionSnapshot)
        XCTAssertFalse(playback.engine.isPrivateAuditionActive)
        XCTAssertEqual(playback.engine.auditionGainTrimDb, 0.0, accuracy: 0.001)

        // Closing the final audition session restores prior track, position, and queue safely paused
        await playback.endPrivateAudition(token: compareToken)
        XCTAssertFalse(playback.hasCapturedAuditionSnapshot)
        XCTAssertFalse(playback.engine.isPrivateAuditionActive)
        XCTAssertEqual(playback.engine.auditionGainTrimDb, 0.0, accuracy: 0.001)
        XCTAssertEqual(playback.currentTrack?.id, track0.id)
        XCTAssertEqual(playback.queue.map(\.id), [track0.id, track1.id])
        XCTAssertEqual(playback.currentQueueIndex, 0)
        XCTAssertEqual(playback.currentTime, 1.5, accuracy: 0.1)
        XCTAssertEqual(playback.playbackStatus, .paused)
        XCTAssertFalse(playback.isPlaying)
    }
}

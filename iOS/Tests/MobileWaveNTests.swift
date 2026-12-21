import XCTest
import SonoKeepAudio
import SonoKeepCore
import SonoKeepIntegrations
import SonoKeepSync
@testable import SonoKeep

final class MobileWaveNTests: XCTestCase {

    // MARK: - Helpers

    private func makeTempDirectory() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("SonoKeepWaveNTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func makeIsolatedDefaults() -> UserDefaults {
        let suite = "audio.sonokeep.tests.waveN.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        return defaults
    }

    private func decodeSubsonicSong(id: String, title: String, album: String = "Kind of Blue", suffix: String = "flac") throws -> OpenSubsonicSong {
        let json = """
        {
            "id": "\(id)",
            "title": "\(title)",
            "album": "\(album)",
            "artist": "Miles Davis",
            "track": 1,
            "discNumber": 1,
            "year": 1959,
            "genre": "Jazz",
            "duration": 300,
            "bitRate": 900,
            "bitDepth": 24,
            "samplingRate": 96000,
            "suffix": "\(suffix)"
        }
        """
        return try JSONDecoder().decode(OpenSubsonicSong.self, from: Data(json.utf8))
    }

    private func decodeSubsonicAlbum(id: String, name: String) throws -> OpenSubsonicAlbum {
        let json = """
        {
            "id": "\(id)",
            "name": "\(name)",
            "artist": "Miles Davis",
            "year": 1959,
            "genre": "Jazz",
            "songCount": 5,
            "duration": 2700
        }
        """
        return try JSONDecoder().decode(OpenSubsonicAlbum.self, from: Data(json.utf8))
    }

    // MARK: - TravelVaultPlanner Tests

    func testTravelVaultPlannerAllocatesPinnedLosslessThenTranscodedTail() {
        let pinnedAlbumTrack = Track(
            filePath: "/music/pinned-1.flac",
            fileSize: 50_000_000, // 50 MB lossless
            format: .flac,
            durationSeconds: 300,
            isLossless: true,
            title: "So What",
            artists: ["Miles Davis"],
            album: "Kind of Blue",
            albumArtists: ["Miles Davis"]
        )
        let pinnedSingleTrack = Track(
            filePath: "/music/pinned-2.flac",
            fileSize: 30_000_000, // 30 MB lossless
            format: .flac,
            durationSeconds: 240,
            isLossless: true,
            title: "Take Five",
            artists: ["Dave Brubeck"],
            album: "Time Out",
            albumArtists: ["Dave Brubeck"]
        )
        let tailTrackA = Track(
            filePath: "/music/tail-a.flac",
            fileSize: 45_000_000,
            format: .flac,
            durationSeconds: 200, // @ 192 kbps = 4,800,000 B
            isLossless: true,
            title: "Tail A",
            artists: ["Artist"],
            album: "Other Album",
            albumArtists: ["Artist"]
        )
        let tailTrackB = Track(
            filePath: "/music/tail-b.flac",
            fileSize: 45_000_000,
            format: .flac,
            durationSeconds: 600, // @ 192 kbps = 14,400,000 B (exceeds remaining 10 MB)
            isLossless: true,
            title: "Tail B",
            artists: ["Artist"],
            album: "Other Album",
            albumArtists: ["Artist"]
        )

        let policy = TravelVaultBudgetPolicy(
            isEnabled: true,
            targetBudgetBytes: 90_000_000, // 90 MB budget
            pinnedTrackIDs: [pinnedSingleTrack.id],
            pinnedAlbumKeys: [TravelVaultPlanner.canonicalAlbumKey(for: pinnedAlbumTrack)],
            tailTranscodeBitrateKbps: 192
        )

        let plan = TravelVaultPlanner.plan(
            tracks: [pinnedAlbumTrack, pinnedSingleTrack, tailTrackA, tailTrackB],
            policy: policy
        )

        XCTAssertTrue(plan.fitsBudget)
        XCTAssertEqual(plan.shortfallBytes, 0)
        XCTAssertEqual(plan.pinnedLosslessTrackIDs, [pinnedAlbumTrack.id, pinnedSingleTrack.id])
        XCTAssertEqual(plan.pinnedBytes, 80_000_000)
        XCTAssertEqual(plan.tailTranscodeTrackIDs, [tailTrackA.id])
        XCTAssertEqual(plan.estimatedTailBytes, 4_800_000)
        XCTAssertEqual(plan.excludedTrackIDs, [tailTrackB.id])
        XCTAssertEqual(plan.totalEstimatedBytes, 84_800_000)
    }

    func testTravelVaultPlannerReportsExactShortfallWhenPinnedExceedsBudget() {
        let largeLossless = Track(
            filePath: "/music/master.wav",
            fileSize: 120_000_000,
            format: .wav,
            durationSeconds: 400,
            isLossless: true,
            title: "Master",
            artists: ["Ensemble"],
            album: "Vault",
            albumArtists: ["Ensemble"]
        )
        let unpinned = Track(
            filePath: "/music/other.flac",
            fileSize: 20_000_000,
            format: .flac,
            durationSeconds: 180,
            isLossless: true,
            title: "Other",
            artists: ["Ensemble"],
            album: "Other",
            albumArtists: ["Ensemble"]
        )

        let policy = TravelVaultBudgetPolicy(
            isEnabled: true,
            targetBudgetBytes: 100_000_000,
            pinnedTrackIDs: [largeLossless.id],
            pinnedAlbumKeys: [],
            tailTranscodeBitrateKbps: 128
        )

        let plan = TravelVaultPlanner.plan(tracks: [largeLossless, unpinned], policy: policy)
        XCTAssertFalse(plan.fitsBudget)
        XCTAssertEqual(plan.shortfallBytes, 20_000_000)
        XCTAssertEqual(plan.pinnedLosslessTrackIDs, [largeLossless.id])
        XCTAssertTrue(plan.tailTranscodeTrackIDs.isEmpty)
        XCTAssertEqual(plan.excludedTrackIDs, [unpinned.id])
    }

    // MARK: - OpenSubsonic Permanent Pinned vs Rolling LRU Cache & Transcode Profiles

    @MainActor
    func testOpenSubsonicPermanentPinnedCacheSurvivesRollingLRUEviction() throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = MobileOpenSubsonicStore(
            userDefaults: makeIsolatedDefaults(),
            cacheDirectory: dir.appendingPathComponent("subsonic-cache", isDirectory: true),
            networkClassProvider: { .wifi }
        )
        _ = try store.addOrUpdateProfile(
            name: "Navidrome",
            serverURL: "https://music.example.local:4533",
            username: "listener",
            password: "secret",
            maxOfflineCacheMB: 128
        )

        let fm = FileManager.default
        try fm.createDirectory(at: store.pinnedCacheDirectory, withIntermediateDirectories: true)
        try fm.createDirectory(at: store.rollingCacheDirectory, withIntermediateDirectories: true)

        let pinnedFile = store.pinnedCacheDirectory.appendingPathComponent("pinned-1.flac")
        let rollingOld = store.rollingCacheDirectory.appendingPathComponent("rolling-old.flac")
        let rollingNew = store.rollingCacheDirectory.appendingPathComponent("rolling-new.flac")

        try Data(repeating: 0xAA, count: 4_000).write(to: pinnedFile)
        try Data(repeating: 0xBB, count: 3_000).write(to: rollingOld)
        try Data(repeating: 0xCC, count: 3_000).write(to: rollingNew)

        let oldDate = Date(timeIntervalSinceNow: -3_600)
        let newDate = Date()
        try fm.setAttributes([.modificationDate: oldDate], ofItemAtPath: rollingOld.path)
        try fm.setAttributes([.modificationDate: newDate], ofItemAtPath: rollingNew.path)

        store.scanOfflineCacheInventory()
        XCTAssertTrue(store.isSongPinned("pinned-1"))
        XCTAssertEqual(store.pinnedCacheBytes, 4_000)
        XCTAssertEqual(store.rollingCacheBytes, 6_000)

        // Enforce a 4 KB rolling budget: oldest rolling file (3 KB) MUST be evicted,
        // newest rolling file (3 KB) stays, and permanent pinned file (4 KB) MUST NEVER be evicted.
        store.enforceOfflineCacheBudget(maxBytesOverride: 4_000)

        XCTAssertTrue(fm.fileExists(atPath: pinnedFile.path), "Permanent pinned file must never be evicted by LRU")
        XCTAssertFalse(fm.fileExists(atPath: rollingOld.path), "Oldest rolling LRU file must be evicted first")
        XCTAssertTrue(fm.fileExists(atPath: rollingNew.path), "Newest rolling LRU file should remain within budget")
        XCTAssertTrue(store.isSongCachedOffline("pinned-1"))
        XCTAssertFalse(store.isSongCachedOffline("rolling-old"))
        XCTAssertTrue(store.isSongCachedOffline("rolling-new"))
    }

    @MainActor
    func testOpenSubsonicWiFiVsCellularTranscodeProfilesAndOfflineSnapshot() throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }

        let defaults = makeIsolatedDefaults()
        let cacheDir = dir.appendingPathComponent("subsonic-cache", isDirectory: true)
        let store = MobileOpenSubsonicStore(
            userDefaults: defaults,
            cacheDirectory: cacheDir,
            networkClassProvider: { .cellular }
        )

        let profile = try store.addOrUpdateProfile(
            name: "Home Server",
            serverURL: "https://music.example.local:4533",
            username: "listener",
            password: "secret",
            maxOfflineCacheMB: 512,
            wifiTranscodeProfile: .originalLossless,
            cellularTranscodeProfile: .mp3128
        )

        XCTAssertEqual(store.effectiveTranscodeProfile(for: .wifi), .originalLossless)
        XCTAssertEqual(store.effectiveTranscodeProfile(for: .cellular), .mp3128)
        // Default uses injected networkClassProvider (.cellular)
        XCTAssertEqual(store.effectiveTranscodeProfile(), .mp3128)

        let song = try decodeSubsonicSong(id: "song-99", title: "Blue in Green")
        let wifiURL = try store.streamURL(for: song, network: .wifi)
        let cellularURL = try store.streamURL(for: song, network: .cellular)

        let wifiQuery = Dictionary(
            uniqueKeysWithValues: (URLComponents(url: wifiURL, resolvingAgainstBaseURL: false)?.queryItems ?? [])
                .map { ($0.name, $0.value ?? "") }
        )
        let cellularQuery = Dictionary(
            uniqueKeysWithValues: (URLComponents(url: cellularURL, resolvingAgainstBaseURL: false)?.queryItems ?? [])
                .map { ($0.name, $0.value ?? "") }
        )

        XCTAssertEqual(wifiQuery["format"], "raw")
        XCTAssertNil(wifiQuery["maxBitRate"])
        XCTAssertEqual(cellularQuery["format"], "mp3")
        XCTAssertEqual(cellularQuery["maxBitRate"], "128")

        // Switch cellular to Opus 192 and verify
        store.updateTranscodeProfiles(wifi: .aac192, cellular: .opus192, for: profile.id)
        XCTAssertEqual(store.effectiveTranscodeProfile(for: .wifi), .aac192)
        XCTAssertEqual(store.effectiveTranscodeProfile(for: .cellular), .opus192)

        // Persist offline JSON catalog snapshot and verify cold-start offline reload
        let album = try decodeSubsonicAlbum(id: "alb-1", name: "Kind of Blue")
        store.seedOfflineCatalogSnapshot(albums: [album], songsByAlbumID: [album.id: [song]])
        XCTAssertTrue(FileManager.default.fileExists(atPath: store.offlineCatalogSnapshotURL.path))

        let offlineReloaded = MobileOpenSubsonicStore(
            userDefaults: defaults,
            cacheDirectory: cacheDir,
            networkClassProvider: { .offline }
        )
        XCTAssertEqual(offlineReloaded.albums.map(\.id), ["alb-1"])
        XCTAssertEqual(offlineReloaded.cachedSongs(forAlbumID: "alb-1").map(\.id), ["song-99"])
        XCTAssertTrue(offlineReloaded.isUsingOfflineCatalogSnapshot)
    }

    // MARK: - Wave N Database Round-Trip Tests

    func testWaveNDatabaseRoundTripMarginaliaVaultLedgerAndHearingDose() async throws {
        let db = try LibraryDatabase.inMemory()
        let track = Track(
            filePath: "/vault/test.flac",
            fileSize: 24_000_000,
            format: .flac,
            durationSeconds: 312,
            isLossless: true,
            title: "Flamenco Sketches",
            artists: ["Miles Davis"],
            album: "Kind of Blue",
            albumArtists: ["Miles Davis"]
        )
        try await db.upsertTrack(track)

        // 1. TrackMarginalia round-trip + open Markdown/JSON export
        let note = TrackMarginalia(
            trackID: track.id,
            timestampSeconds: 124.5,
            note: "Muted trumpet entrance with studio room decay",
            category: .mastering,
            bookletPageIndex: 3
        )
        try await db.upsertTrackMarginalia(note)
        let fetchedNotes = try await db.fetchTrackMarginalia(trackID: track.id)
        XCTAssertEqual(fetchedNotes.count, 1)
        XCTAssertEqual(fetchedNotes.first?.category, .mastering)
        XCTAssertEqual(fetchedNotes.first?.bookletPageIndex, 3)

        let md = MarginaliaExporter.markdown(track: track, items: fetchedNotes)
        XCTAssertTrue(md.contains("[02:04]"))
        XCTAssertTrue(md.contains("Booklet p. 4"))
        let jsonData = try MarginaliaExporter.jsonData(track: track, items: fetchedNotes)
        XCTAssertFalse(jsonData.isEmpty)

        try await db.deleteTrackMarginalia(id: note.id)
        let afterDeleteNotes = try await db.fetchTrackMarginalia(trackID: track.id)
        XCTAssertTrue(afterDeleteNotes.isEmpty)

        // 2. VaultLedgerEntry round-trip
        let ledger = VaultLedgerEntry(
            trackID: track.id,
            filePath: track.filePath,
            flacMD5Valid: true,
            sha256Hex: "abc123file",
            decodedPCMSHA256: "def456pcm",
            status: .verified,
            detail: "Clean lossless verification"
        )
        try await db.upsertVaultLedgerEntry(ledger)
        let latest = try await db.fetchLatestVaultLedgerEntry(trackID: track.id)
        XCTAssertEqual(latest?.status, .verified)
        XCTAssertEqual(latest?.decodedPCMSHA256, "def456pcm")
        let verifiedOnly = try await db.fetchVaultLedgerEntries(status: .verified)
        XCTAssertEqual(verifiedOnly.map(\.id), [ledger.id])

        // 3. HearingDoseDailyRecord accumulation round-trip
        let fixedDate = Date(timeIntervalSince1970: 1_760_000_000)
        let dayKey = HearingDoseMath.dayKey(for: fixedDate)
        let first = try await db.recordHearingDoseExposure(addSeconds: 1_800, atSPLdB: 85.0, now: fixedDate)
        let second = try await db.recordHearingDoseExposure(addSeconds: 1_800, atSPLdB: 85.0, now: fixedDate)
        XCTAssertEqual(first.dayKey, dayKey)
        XCTAssertEqual(second.listeningSeconds, 3_600, accuracy: 0.01)
        // 1 hour out of 8 hours at 85 dB NIOSH REL = 12.5%
        XCTAssertEqual(second.nioshDosePercent, 12.5, accuracy: 0.05)

        let storedDose = try await db.fetchHearingDoseDaily(dayKey: dayKey)
        XCTAssertEqual(storedDose?.listeningSeconds ?? 0, 3_600, accuracy: 0.01)
        XCTAssertEqual(storedDose?.estimatedEquivalentSPLdB ?? 0, 85.0, accuracy: 0.05)
    }

    // MARK: - StudioLink & SKS3SidecarBundle Encoding + MobileSyncManager Merge Tests

    @MainActor
    func testStudioLinkPayloadAndSKS3SidecarBundleEncodingAndMerge() async throws {
        // 1. StudioLinkMeterPayload & Handoff round-trip
        let meters = StudioLinkMeterPayload(
            leftRMSdBFS: -16.4,
            rightRMSdBFS: -17.1,
            leftPeakdBFS: -3.2,
            rightPeakdBFS: -3.8,
            momentaryLUFS: -14.2,
            shortTermLUFS: -14.8,
            integratedLUFS: -15.1,
            correlation: 0.92,
            clippedSampleCount: 0,
            sampleRateHz: 192_000,
            bitDepth: 24,
            outputDeviceName: "RME ADI-2 DAC FS",
            isBitPerfect: true,
            trackTitle: "Aja",
            artistName: "Steely Dan",
            albumName: "Aja",
            currentTimeSeconds: 95.5,
            durationSeconds: 477.0,
            isPlaying: true
        )
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601

        let metersData = try encoder.encode(meters)
        let decodedMeters = try decoder.decode(StudioLinkMeterPayload.self, from: metersData)
        XCTAssertEqual(decodedMeters.outputDeviceName, "RME ADI-2 DAC FS")
        XCTAssertTrue(decodedMeters.isBitPerfect)
        XCTAssertEqual(decodedMeters.sampleRateHz, 192_000, accuracy: 0.1)
        XCTAssertEqual(decodedMeters.shortTermLUFS, -14.8, accuracy: 0.01)

        // 2. SKS3SidecarBundle partial/backward-compatible decode
        let minimalBundle = try decoder.decode(SKS3SidecarBundle.self, from: Data("{}".utf8))
        XCTAssertTrue(minimalBundle.marginalia.isEmpty)
        XCTAssertTrue(minimalBundle.hearingDoseRecords.isEmpty)
        XCTAssertTrue(minimalBundle.savedQueues.isEmpty)

        // 3. MobileSyncManager buildLocalSidecarBundle -> applyRemoteSidecarBundle round-trip
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }

        let sourceDB = try LibraryDatabase.inMemory()
        let destDB = try LibraryDatabase.inMemory()
        let sourceNotes = LocalAlbumNotesStore(storageURL: dir.appendingPathComponent("src-notes.json"))
        let destNotes = LocalAlbumNotesStore(storageURL: dir.appendingPathComponent("dst-notes.json"))

        let trackID = UUID()
        let edition = PhysicalEdition(
            albumKey: "miles davis|kind of blue",
            artist: "Miles Davis",
            title: "Kind of Blue",
            format: .lp12,
            label: "Columbia",
            catalogNumber: "CS 8163"
        )
        try await sourceDB.upsertPhysicalEdition(edition)
        try await sourceDB.upsertTrackMarginalia(TrackMarginalia(
            trackID: trackID,
            timestampSeconds: 42.0,
            note: "Bill Evans chord voicing",
            category: .scoreCue
        ))
        try await sourceDB.upsertHearingDoseDaily(HearingDoseDailyRecord(
            dayKey: "2026-12-21",
            listeningSeconds: 2_400,
            estimatedEquivalentSPLdB: 76.0,
            nioshDosePercent: 1.0,
            whoDosePercent: 4.5
        ))
        try await sourceNotes.save(
            albumKey: "miles davis|kind of blue",
            albumTitle: "Kind of Blue",
            albumArtist: "Miles Davis",
            note: "Six-eye mono pressing"
        )

        let sourceSync = MobileSyncManager(
            database: sourceDB,
            stateDirectoryURL: dir.appendingPathComponent("src-state", isDirectory: true),
            localPeerID: "mac-source",
            observeAppLifecycle: false,
            albumNotesStore: sourceNotes
        )
        let destSync = MobileSyncManager(
            database: destDB,
            stateDirectoryURL: dir.appendingPathComponent("dst-state", isDirectory: true),
            localPeerID: "ipad-dest",
            observeAppLifecycle: false,
            albumNotesStore: destNotes
        )

        let bundle = try await sourceSync.buildLocalSidecarBundle()
        let wireData = try encoder.encode(bundle)
        let decodedBundle = try decoder.decode(SKS3SidecarBundle.self, from: wireData)

        let applied = try await destSync.applyRemoteSidecarBundle(decodedBundle)
        XCTAssertGreaterThanOrEqual(applied, 4)

        let destEditions = try await destDB.fetchAllPhysicalEditions()
        let destMarginalia = try await destDB.fetchAllTrackMarginalia()
        let destDose = try await destDB.fetchHearingDoseDaily(dayKey: "2026-12-21")
        let destNote = await destNotes.note(forKey: "miles davis|kind of blue")

        XCTAssertEqual(destEditions.first?.catalogNumber, "CS 8163")
        XCTAssertEqual(destMarginalia.first?.note, "Bill Evans chord voicing")
        XCTAssertEqual(destDose?.listeningSeconds ?? 0, 2_400, accuracy: 0.01)
        XCTAssertEqual(destNote?.note, "Six-eye mono pressing")
    }

    // MARK: - EarMatchProbeConfig Safety Clamp Tests

    func testEarMatchProbeConfigHardLimitsOutputToMinus24DBFS() throws {
        // Direct initializer clamp
        var cfg = EarMatchProbeConfig(mode: .sweptSine, frequencyHz: 6_500, levelDBFS: 0.0)
        XCTAssertLessThanOrEqual(cfg.levelDBFS, -24.0)

        // Direct mutation clamp (including +12 dBFS and NaN)
        cfg.levelDBFS = 12.0
        XCTAssertLessThanOrEqual(cfg.levelDBFS, -24.0)
        cfg.levelDBFS = .nan
        XCTAssertLessThanOrEqual(cfg.levelDBFS, -24.0)

        // Malicious JSON decode clamp
        let unsafeJSON = #"{"mode":"narrowbandNoise","frequencyHz":4000,"levelDBFS":6.0,"balance":0,"bandwidthOctaves":0.333,"durationSeconds":1.0}"#
        let decoded = try JSONDecoder().decode(EarMatchProbeConfig.self, from: Data(unsafeJSON.utf8))
        XCTAssertLessThanOrEqual(decoded.levelDBFS, EarMatchProbeConfig.maxSafeLevelDBFS)

        // Rendered PCM samples across all 4 modes never exceed 10^(-24/20)
        let maxPeak = Float(EarMatchSweepGenerator.maxSafeLinearPeak) + 1e-6
        for mode in EarMatchMode.allCases {
            let probe = EarMatchProbeConfig(mode: mode, frequencyHz: 1_000, levelDBFS: -24.0, durationSeconds: 0.5)
            let rendered = EarMatchSweepGenerator.render(config: probe, sampleRate: 48_000)
            XCTAssertFalse(rendered.left.isEmpty)
            let peakL = rendered.left.map(abs).max() ?? 0
            let peakR = rendered.right.map(abs).max() ?? 0
            XCTAssertLessThanOrEqual(peakL, maxPeak, "Mode \(mode) left peak exceeded -24 dBFS")
            XCTAssertLessThanOrEqual(peakR, maxPeak, "Mode \(mode) right peak exceeded -24 dBFS")
            XCTAssertEqual(rendered.left.first, 0.0)
            XCTAssertEqual(rendered.left.last, 0.0)
        }
    }
}

import CarPlay
import Foundation
import SwiftUI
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

    // MARK: - Music server

    @MainActor
    private func makeStubbedServer(cacheMB: Int = 512) throws -> MobileOpenSubsonicStore {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StubMusicServer.self]
        let store = MobileOpenSubsonicStore(
            userDefaults: makeIsolatedDefaults(), cacheDirectory: try makeTempDirectory(),
            urlSession: URLSession(configuration: config), networkClassProvider: { .wifi }
        )
        _ = try store.addOrUpdateProfile(
            name: "Stub", serverURL: "https://music.example.local:4533", username: "listener", password: "secret",
            maxOfflineCacheMB: cacheMB, wifiTranscodeProfile: .originalLossless, cellularTranscodeProfile: .mp3128
        )
        return store
    }

    @MainActor
    func testServerErrorIsNotSavedAsASong() async throws {
        let store = try makeStubbedServer()
        StubMusicServer.reply = { _ in
            ("application/json", Data(#"{"subsonic-response":{"status":"failed","error":{"code":40,"message":"Wrong username or password"}}}"#.utf8))
        }
        let song = try decodeSubsonicSong(id: "s1", title: "Not Audio")
        do {
            _ = try await store.downloadSongForOffline(song)
            XCTFail("An error message is not a song")
        } catch OpenSubsonicError.serverError(let code, _) {
            XCTAssertEqual(code, 40)
        }
        XCTAssertFalse(store.isSongCachedOffline("s1"))
    }

    @MainActor
    func testCatalogLoadsEveryAlbum() async throws {
        let store = try makeStubbedServer()
        StubMusicServer.reply = { url in
            let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            guard url.path.contains("getAlbumList2") else {
                return ("application/json", Data(#"{"subsonic-response":{"status":"ok","version":"1.16.1"}}"#.utf8))
            }
            let offset = Int(query.first { $0.name == "offset" }?.value ?? "") ?? 0
            let size = Int(query.first { $0.name == "size" }?.value ?? "") ?? 0
            let albums = (offset..<max(offset, min(offset + size, 1_037))).map { #"{"id":"a\#($0)","name":"Album \#($0)","artist":"X"}"# }
            return ("application/json", Data(#"{"subsonic-response":{"status":"ok","albumList2":{"album":[\#(albums.joined(separator: ","))]}}}"#.utf8))
        }
        await store.loadCatalog()
        XCTAssertNil(store.lastError)
        XCTAssertEqual(store.albums.count, 1_037)
    }

    @MainActor
    func testLongServerPlaylistPlaysToItsEndAndKeepsQueuedFiles() async throws {
        let store = try makeStubbedServer()
        let wav = try makeTempDirectory().appendingPathComponent("tone.wav")
        try writeSilentWAV(to: wav)
        let audio = try Data(contentsOf: wav)
        StubMusicServer.reply = { _ in ("audio/wav", audio) }
        let songs = try (1...20).map { try decodeSubsonicSong(id: "song\($0)", title: "Song \($0)", suffix: "wav") }
        let playback = MobilePlaybackController(
            database: try LibraryDatabase.inMemory(), engine: MobileAudioEngine(enableAudioSession: false),
            userDefaults: makeIsolatedDefaults(), enableSystemIntegration: false
        )
        defer { playback.stopPlayback() }
        await store.playSongs(songs, via: playback)
        playback.pausePlayback()
        await eventually(within: 15) { playback.queue.count >= 13 }
        XCTAssertEqual(playback.queue.count, 13, "Twelve songs ahead are enough for now")
        // Even without any room in the cache, files still needed by the queue stay.
        store.enforceOfflineCacheBudget(maxBytesOverride: 1)
        XCTAssertTrue(playback.queue.dropFirst(playback.currentQueueIndex).allSatisfy { FileManager.default.fileExists(atPath: $0.filePath) })
        await playback.playQueueIndex(10)
        playback.pausePlayback()
        await eventually(within: 15) { playback.queue.count >= 20 }
        XCTAssertEqual(playback.queue.count, 20)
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

    // MARK: - Astra Audit Regression Tests (M8, C2/H1/H2/M5, H7/H8/M6, H9/H10/M3/M4, Mini-Player)

    private func writeSilentWAV(to url: URL, sampleRate: Int = 48_000, frameCount: Int = 24_000) throws {
        let channels: UInt16 = 2
        let bitsPerSample: UInt16 = 16
        let blockAlign = channels * (bitsPerSample / 8)
        let byteRate = UInt32(sampleRate) * UInt32(blockAlign)
        let dataSize = UInt32(frameCount) * UInt32(blockAlign)
        let riffSize = UInt32(36) + dataSize

        var data = Data()
        data.append(contentsOf: "RIFF".utf8)
        var leRiff = riffSize.littleEndian
        data.append(Data(bytes: &leRiff, count: 4))
        data.append(contentsOf: "WAVEfmt ".utf8)
        var fmtSize = UInt32(16).littleEndian
        data.append(Data(bytes: &fmtSize, count: 4))
        var audioFormat = UInt16(1).littleEndian
        data.append(Data(bytes: &audioFormat, count: 2))
        var leChannels = channels.littleEndian
        data.append(Data(bytes: &leChannels, count: 2))
        var leSampleRate = UInt32(sampleRate).littleEndian
        data.append(Data(bytes: &leSampleRate, count: 4))
        var leByteRate = byteRate.littleEndian
        data.append(Data(bytes: &leByteRate, count: 4))
        var leBlockAlign = blockAlign.littleEndian
        data.append(Data(bytes: &leBlockAlign, count: 2))
        var leBits = bitsPerSample.littleEndian
        data.append(Data(bytes: &leBits, count: 2))
        data.append(contentsOf: "data".utf8)
        var leDataSize = dataSize.littleEndian
        data.append(Data(bytes: &leDataSize, count: 4))
        data.append(Data(count: Int(dataSize)))
        try data.write(to: url, options: .atomic)
    }

    @MainActor
    func testSongCountSleepTimerTwoSongsAdvancesToSecondSongAndStopsAfterCompletion() async throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }

        var tracks: [Track] = []
        for idx in 1...3 {
            let wavURL = dir.appendingPathComponent("sleep_\(idx).wav")
            try writeSilentWAV(to: wavURL)
            tracks.append(Track(
                filePath: wavURL.path,
                fileSize: 96_044,
                format: .wav,
                sampleRate: 48_000,
                bitDepth: 16,
                channels: 2,
                durationSeconds: 0.5,
                isLossless: true,
                title: "Sleep Track \(idx)",
                artists: ["Ensemble"],
                album: "Nocturnes",
                albumArtists: ["Ensemble"],
                trackNumber: idx
            ))
        }

        let db = try LibraryDatabase.inMemory()
        try await db.upsertTracks(tracks)
        let controller = MobilePlaybackController(
            database: db,
            engine: MobileAudioEngine(enableAudioSession: false),
            musicDirectoryURL: dir,
            userDefaults: makeIsolatedDefaults(),
            enableSystemIntegration: false
        )

        await controller.play(tracks: tracks, startingAt: 0)
        XCTAssertEqual(controller.currentTrack?.id, tracks[0].id)
        XCTAssertEqual(controller.currentQueueIndex, 0)

        // Arm "Stop after 2 songs": track 1 completion MUST advance into track 2 (NOT stop prematurely).
        controller.setSleepTimer(songs: 2)
        XCTAssertEqual(controller.sleepTimerRemainingSongs, 2)
        XCTAssertFalse(controller.sleepTimerEndOfSong)
        XCTAssertEqual(controller.sleepTimerMode, .off)

        await controller.handleStreamCompleted()

        XCTAssertEqual(controller.currentQueueIndex, 1, "2-song sleep timer must advance to song 2 after song 1 completes")
        XCTAssertEqual(controller.currentTrack?.id, tracks[1].id)
        XCTAssertTrue(controller.isPlaying, "Song 2 must play to completion before stopping")
        XCTAssertEqual(controller.sleepTimerRemainingSongs, 1)
        XCTAssertTrue(controller.sleepTimerEndOfSong)
        XCTAssertEqual(controller.sleepTimerMode, .endOfSong)

        // Now song 2 completes: playback must stop cleanly without advancing to song 3.
        await controller.handleStreamCompleted()

        XCTAssertFalse(controller.isPlaying, "2-song sleep timer must stop after song 2 completes")
        XCTAssertEqual(controller.currentTrack?.id, tracks[1].id, "Must not advance to track 3 after stopping")
        XCTAssertNil(controller.sleepTimerRemainingSongs)
        XCTAssertFalse(controller.sleepTimerEndOfSong)
        XCTAssertEqual(controller.sleepTimerMode, .off)

        // Mini-player swipe-down dismissal hides bar while preserving queue, and resets on resume.
        controller.dismissMiniPlayer()
        XCTAssertTrue(controller.isMiniPlayerDismissed)
        XCTAssertEqual(controller.queue.count, 3)
        XCTAssertEqual(controller.currentTrack?.id, tracks[1].id)

        controller.resumePlayback()
        XCTAssertFalse(controller.isMiniPlayerDismissed)
        controller.stopPlayback()
    }

    @MainActor
    func testSidecarMergeEngineStaleDeviceTimestampPrecedenceLinkPreservationAndScopeFiltering() async throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }

        let db = try LibraryDatabase.inMemory()
        let notesStore = LocalAlbumNotesStore(storageURL: dir.appendingPathComponent("mobile-notes.json"))
        let syncManager = MobileSyncManager(
            database: db,
            stateDirectoryURL: dir.appendingPathComponent("mobile-state", isDirectory: true),
            localPeerID: "iphone-local",
            observeAppLifecycle: false,
            albumNotesStore: notesStore
        )

        let tOld = Date(timeIntervalSince1970: 1_760_000_000)
        let tNew = Date(timeIntervalSince1970: 1_760_010_000)
        let tDeleted = Date(timeIntervalSince1970: 1_760_020_000)

        let trackA = Track(
            filePath: "/music/a.flac",
            fileSize: 10_000_000,
            format: .flac,
            durationSeconds: 210,
            isLossless: true,
            title: "So What",
            artists: ["Miles Davis"],
            album: "Kind of Blue",
            albumArtists: ["Miles Davis"]
        )
        let trackB = Track(
            filePath: "/music/b.flac",
            fileSize: 12_000_000,
            format: .flac,
            durationSeconds: 240,
            isLossless: true,
            title: "Freddie Freeloader",
            artists: ["Miles Davis"],
            album: "Kind of Blue",
            albumArtists: ["Miles Davis"]
        )
        let trackOutOfScope = Track(
            filePath: "/music/other.flac",
            fileSize: 11_000_000,
            format: .flac,
            durationSeconds: 180,
            isLossless: true,
            title: "Take Five",
            artists: ["Dave Brubeck"],
            album: "Time Out",
            albumArtists: ["Dave Brubeck"]
        )
        try await db.upsertTracks([trackA, trackB, trackOutOfScope])

        // Seed newer local state on mobile
        let marginaliaID = UUID()
        let deletedMarginaliaID = UUID()
        let editionID = UUID()
        let albumKey = AlbumGrouper.canonicalAlbumKey(for: trackA)

        try await db.upsertTrackMarginalia(TrackMarginalia(
            id: marginaliaID,
            trackID: trackA.id,
            timestampSeconds: 30.0,
            note: "Newer mobile mastering note",
            category: .mastering,
            createdAt: tOld,
            updatedAt: tNew
        ))
        try await db.upsertTrackMarginalia(TrackMarginalia(
            id: deletedMarginaliaID,
            trackID: trackA.id,
            timestampSeconds: 60.0,
            note: "Soon tombstoned note",
            category: .listening,
            createdAt: tOld,
            updatedAt: tOld
        ))
        try await db.upsertTrackMarginalia(TrackMarginalia(
            trackID: trackOutOfScope.id,
            timestampSeconds: 15.0,
            note: "Out-of-scope note",
            category: .listening,
            createdAt: tNew,
            updatedAt: tNew
        ))
        try await notesStore.save(
            albumKey: albumKey,
            albumTitle: "Kind of Blue",
            albumArtist: "Miles Davis",
            note: "Newer six-eye pressing note",
            updatedAt: tNew
        )
        let newerEdition = PhysicalEdition(
            id: editionID,
            albumKey: albumKey,
            artist: "Miles Davis",
            title: "Kind of Blue (Six-Eye)",
            format: .lp12,
            label: "Columbia",
            catalogNumber: "CL 1355",
            createdAt: tOld,
            updatedAt: tNew
        )
        try await db.upsertPhysicalEdition(newerEdition)
        try await db.setPhysicalEditionLinks(editionID: editionID, links: [
            PhysicalEditionLink(editionID: editionID, trackID: trackA.id, role: .needleDrop, createdAt: tNew),
            PhysicalEditionLink(editionID: editionID, trackID: trackB.id, role: .needleDrop, createdAt: tNew)
        ])

        // Incoming bundle from a STALE device carrying older timestamps, a partial link subset (+1 new link),
        // and a tombstone deleting `deletedMarginaliaID`.
        let staleIncoming = SKS3SidecarBundle(
            originDeviceID: "mac-stale",
            playEvents: [
                PlayEventRecord(trackID: trackA.id, playedAt: tOld, durationSeconds: 210, completed: true),
                PlayEventRecord(trackID: trackA.id, playedAt: tOld, durationSeconds: 210, completed: true)
            ],
            albumNotes: [
                AlbumNoteRecord(
                    albumKey: albumKey,
                    albumTitle: "Kind of Blue",
                    albumArtist: "Miles Davis",
                    note: "STALE note that must NOT win",
                    updatedAt: tOld
                )
            ],
            physicalEditions: [
                PhysicalEdition(
                    id: editionID,
                    albumKey: albumKey,
                    artist: "Miles Davis",
                    title: "STALE edition title",
                    format: .lp12,
                    label: "Columbia",
                    catalogNumber: "STALE-001",
                    createdAt: tOld,
                    updatedAt: tOld
                )
            ],
            physicalEditionLinks: [
                // Only references trackA + trackOutOfScope (omits trackB!) — merge must preserve trackB!
                PhysicalEditionLink(editionID: editionID, trackID: trackA.id, role: .needleDrop, createdAt: tOld),
                PhysicalEditionLink(editionID: editionID, trackID: trackOutOfScope.id, role: .matchedRelease, createdAt: tNew)
            ],
            marginalia: [
                TrackMarginalia(
                    id: marginaliaID,
                    trackID: trackA.id,
                    timestampSeconds: 30.0,
                    note: "STALE marginalia that must NOT overwrite newer local note",
                    category: .listening,
                    createdAt: tOld,
                    updatedAt: tOld
                )
            ],
            tombstones: [
                SidecarTombstone(
                    entityKind: SidecarMergeEngine.EntityKind.marginalia,
                    entityID: deletedMarginaliaID.uuidString,
                    deletedAt: tDeleted
                )
            ]
        )

        _ = try await syncManager.applyRemoteSidecarBundle(staleIncoming)

        // 1. Newer local records survive stale incoming overwrite
        let mergedNotes = try await db.fetchTrackMarginalia(trackID: trackA.id)
        XCTAssertEqual(mergedNotes.count, 1, "Tombstoned marginalia must be deleted and not resurrected")
        XCTAssertEqual(mergedNotes.first?.id, marginaliaID)
        XCTAssertEqual(mergedNotes.first?.note, "Newer mobile mastering note")

        let storedAlbumNote = await notesStore.note(forKey: albumKey)
        XCTAssertEqual(storedAlbumNote?.note, "Newer six-eye pressing note")

        let storedEditions = try await db.fetchAllPhysicalEditions()
        XCTAssertEqual(storedEditions.first?.catalogNumber, "CL 1355")

        // 2. Physical edition links are union-merged (existing trackB link is NEVER dropped!)
        let storedLinks = try await db.fetchPhysicalEditionLinks(editionID: editionID)
        XCTAssertEqual(
            Set(storedLinks.map(\.trackID)),
            Set([trackA.id, trackB.id, trackOutOfScope.id]),
            "Partial incoming link list must union-merge without dropping existing local links"
        )

        // 3. Play events deduplicate durably across replays
        _ = try await syncManager.applyRemoteSidecarBundle(staleIncoming)
        let allPlayEvents = try await db.fetchPlayEvents()
        XCTAssertEqual(allPlayEvents.count, 1, "Duplicate play events must deduplicate durably")

        // 4. Scoped export strictly filters out-of-scope tracks and library-wide records
        try await db.upsertSavedQueue(SavedQueue(name: "Library-Wide Queue", trackIDs: [trackA.id]))
        let albumOnlyScope = SyncScopeConfiguration(
            syncEntireLibrary: false,
            albumKeys: [albumKey]
        )
        let scopedBundle = try await syncManager.buildLocalSidecarBundle(forScope: albumOnlyScope)
        XCTAssertFalse(scopedBundle.marginalia.contains(where: { $0.trackID == trackOutOfScope.id }))
        XCTAssertTrue(scopedBundle.marginalia.contains(where: { $0.trackID == trackA.id }))
        XCTAssertTrue(scopedBundle.savedQueues.isEmpty, "Library-wide saved queues must not leak into partial peer scopes")

        // 5. Pagination splits large bundles safely under maxEncodedBytes
        let pages = SidecarMergeEngine.paginate(scopedBundle, maxEncodedBytes: 512)
        XCTAssertGreaterThanOrEqual(pages.count, 1)
        for (idx, page) in pages.enumerated() {
            XCTAssertEqual(page.pageIndex, idx)
            XCTAssertEqual(page.totalPages, pages.count)
        }
    }

    @MainActor
    func testHearingDoseCountsHowLoudTheSongIs() {
        var loud = Track(filePath: "/loud.flac", format: .flac, sampleRate: 44_100, bitDepth: 16, isLossless: true)
        loud.replayGainTrackDb = -10
        XCTAssertEqual(MobilePlaybackController.levelAboveTypicalSongDb(track: loud, replayGainDb: nil), 6, accuracy: 1e-9)
        XCTAssertEqual(MobilePlaybackController.levelAboveTypicalSongDb(track: loud, replayGainDb: -10), -4, accuracy: 1e-9)
        XCTAssertEqual(MobilePlaybackController.levelAboveTypicalSongDb(track: nil, replayGainDb: nil), 0)
        // Surround levelled by ReplayGain is as loud at the ear as levelled stereo, although the gain is 7.7 dB higher.
        loud.channels = 6
        XCTAssertEqual(MobilePlaybackController.levelAboveTypicalSongDb(track: loud, replayGainDb: -10 + 7.655), -4, accuracy: 0.001)
    }

    @MainActor
    func testSingleOwnerHearingDoseLegacyMigrationAndUpstreamStereoMatrixHeadroom() async throws {
        let db = try LibraryDatabase.inMemory()
        let defaults = makeIsolatedDefaults()

        // Seed legacy MobileNightContourView UserDefaults keys before controller init
        let legacyContour = NightContourSettings(
            isEnabled: true,
            referenceSPLdB: 82.0,
            listeningVolumeLinear: 0.35,
            maxBassBoostDb: 9.0,
            maxTrebleBoostDb: 5.0
        )
        let legacyData = try JSONEncoder().encode(legacyContour)
        defaults.set(legacyData, forKey: "audio.sonokeep.mobile.waveN.nightContour.v1")
        defaults.set(-3.5, forKey: "audio.sonokeep.mobile.waveN.fineTrimDb.iPhone Speaker")

        let engine = MobileAudioEngine(enableAudioSession: false)
        let controller = MobilePlaybackController(
            database: db,
            engine: engine,
            userDefaults: defaults,
            legacyDefaults: nil,
            enableSystemIntegration: false
        )

        // 1. Legacy keys migrated once into controller & engine, and legacy keys removed (H8)
        XCTAssertTrue(controller.nightContourSettings.isEnabled)
        XCTAssertEqual(controller.nightContourSettings.referenceSPLdB, 82.0, accuracy: 0.01)
        XCTAssertEqual(controller.fineDigitalTrimDb, -3.5, accuracy: 0.01)
        XCTAssertEqual(engine.nightContourSettings, controller.nightContourSettings)
        XCTAssertEqual(engine.fineDigitalTrimDb, -3.5, accuracy: 0.01)
        XCTAssertNil(defaults.object(forKey: "audio.sonokeep.mobile.waveN.nightContour.v1"))
        XCTAssertNil(defaults.object(forKey: "audio.sonokeep.mobile.waveN.fineTrimDb.iPhone Speaker"))

        // 2. Single-owner hearing dose record & reset routed through MobilePlaybackController (H7)
        let fixedNow = Date()
        let logged = try await controller.recordManualHearingDoseExposure(seconds: 900, atSPLdB: 85.0, now: fixedNow)
        XCTAssertEqual(logged.listeningSeconds, 900, accuracy: 0.01)
        XCTAssertEqual(controller.todayHearingDose?.listeningSeconds ?? 0, 900, accuracy: 0.01)

        try await controller.resetTodayHearingDose(now: fixedNow)
        XCTAssertNil(controller.todayHearingDose)
        let dbRecordAfterReset = try await db.fetchHearingDoseDaily(dayKey: HearingDoseMath.dayKey(for: fixedNow))
        XCTAssertNil(dbRecordAfterReset)
        let tombstones = try await db.fetchSidecarTombstones()
        XCTAssertTrue(tombstones.contains(where: {
            $0.entityKind == SidecarMergeEngine.EntityKind.hearingDose
                && $0.entityID == HearingDoseMath.dayKey(for: fixedNow)
        }))

        // 3. Upstream StereoMatrix headroom attenuation (M6) adjusts headroom BEFORE clipping detector,
        // without altering post-detector fineDigitalTrimDb.
        controller.fineDigitalTrimDb = -2.0
        XCTAssertEqual(controller.stereoMatrixSettings.headroomDb, 0.0, accuracy: 0.01)

        let clippingSnapshot = ClippingMetrics(
            clippedSampleCount: 128,
            peakLinear: 1.4125,
            suggestedAttenuationDb: -3.5
        )
        let appliedHeadroom = controller.applySuggestedHeadroomAttenuation(overrideMetrics: clippingSnapshot)
        XCTAssertEqual(appliedHeadroom, -3.5, accuracy: 0.01)
        XCTAssertTrue(controller.stereoMatrixSettings.isEnabled)
        XCTAssertEqual(controller.stereoMatrixSettings.headroomDb, -3.5, accuracy: 0.01)
        XCTAssertEqual(engine.stereoMatrixDSP.currentSettings.headroomDb, -3.5, accuracy: 0.01)
        XCTAssertEqual(controller.fineDigitalTrimDb, -2.0, accuracy: 0.01, "Post-detector fine trim must remain untouched")
        XCTAssertEqual(controller.clippingMetrics.clippedSampleCount, 0)

        // 4. EarMatch preview token clears cleanly on natural completion callback & stopPlayback (H9)
        controller.stopEarMatchPreview()
        XCTAssertNil(controller.activeEarMatchPreviewToken)
        engine.onPrivatePreviewCompleted?()
        XCTAssertNil(controller.activeEarMatchPreviewToken)
    }

    @MainActor
    func testStudioLinkNoFictionalOutputsViewerGatedPollingAndExactHandoffOccurrence() {
        let console = StudioLinkSessionController()
        // H10: No hardcoded fictional output device names before Mac telemetry arrives.
        XCTAssertTrue(console.availableOutputDevices.isEmpty)

        // M3: Polling remains suspended when activeViewers == 0 or scenePhase != .active.
        XCTAssertEqual(console.activeViewers, 0)
        XCTAssertFalse(console.isPollingActive)
        console.beginViewing()
        XCTAssertEqual(console.activeViewers, 1)
        console.setScenePhase(.background)
        XCTAssertFalse(console.isSceneActive)
        XCTAssertFalse(console.isPollingActive)
        console.setScenePhase(.active)
        XCTAssertTrue(console.isSceneActive)
        console.endViewing()
        XCTAssertEqual(console.activeViewers, 0)

        // M4: Exact (trackID, occurrenceIndex) resolution when preceding tracks are missing locally
        // and the active track appears multiple times in Mac's queue.
        let missingID = UUID()
        let trackA = Track(filePath: "/music/a.flac", format: .flac, title: "A")
        let trackB = Track(filePath: "/music/b.flac", format: .flac, title: "B")
        let localByID: [UUID: Track] = [trackA.id: trackA, trackB.id: trackB]

        // Remote queue: [Missing, A (occ 0), B, A (occ 1)], active at index 3 -> must resolve to index 2 (A occ 1)
        let resolvedSecondOcc = StudioLinkSessionController.resolveHandoffQueue(
            remoteTrackIDs: [missingID, trackA.id, trackB.id, trackA.id],
            remoteCurrentIndex: 3,
            resolveTrack: { localByID[$0] }
        )
        XCTAssertEqual(resolvedSecondOcc?.tracks.map(\.id), [trackA.id, trackB.id, trackA.id])
        XCTAssertEqual(resolvedSecondOcc?.activeIndex, 2)
        XCTAssertEqual(resolvedSecondOcc?.activeTrackMatched, true)

        // Remote queue: [Missing, A (occ 0), B, A (occ 1)], active at index 1 -> must resolve to index 0 (A occ 0)
        let resolvedFirstOcc = StudioLinkSessionController.resolveHandoffQueue(
            remoteTrackIDs: [missingID, trackA.id, trackB.id, trackA.id],
            remoteCurrentIndex: 1,
            resolveTrack: { localByID[$0] }
        )
        XCTAssertEqual(resolvedFirstOcc?.activeIndex, 0)
        XCTAssertEqual(resolvedFirstOcc?.activeTrackMatched, true)
    }

    // MARK: - Wave N Release Hardening Regression Tests

    @MainActor
    func testLegacyWaveNDefaultsMigrationFromDistinctLegacySuiteIntoAppGroupDefaults() async throws {
        let db = try LibraryDatabase.inMemory()
        let appGroupDefaults = makeIsolatedDefaults()
        let legacySuite = makeIsolatedDefaults()

        let legacyContour = NightContourSettings(
            isEnabled: true,
            referenceSPLdB: 81.0,
            listeningVolumeLinear: 0.42,
            maxBassBoostDb: 10.5,
            maxTrebleBoostDb: 4.5
        )
        legacySuite.set(try JSONEncoder().encode(legacyContour), forKey: "audio.sonokeep.mobile.waveN.nightContour.v1")
        legacySuite.set(-4.5, forKey: "audio.sonokeep.mobile.waveN.fineTrimDb.iPhone Speaker")

        let engine = MobileAudioEngine(enableAudioSession: false)
        let controller = MobilePlaybackController(
            database: db,
            engine: engine,
            userDefaults: appGroupDefaults,
            legacyDefaults: legacySuite,
            enableSystemIntegration: false
        )

        XCTAssertTrue(controller.nightContourSettings.isEnabled)
        XCTAssertEqual(controller.nightContourSettings.referenceSPLdB, 81.0, accuracy: 0.01)
        XCTAssertEqual(controller.nightContourSettings.listeningVolumeLinear, 0.42, accuracy: 0.01)
        XCTAssertEqual(controller.fineDigitalTrimDb, -4.5, accuracy: 0.01)
        XCTAssertEqual(engine.nightContourSettings, controller.nightContourSettings)
        XCTAssertEqual(engine.fineDigitalTrimDb, -4.5, accuracy: 0.01)

        // Legacy keys MUST be removed from the distinct legacy suite after migration.
        XCTAssertNil(legacySuite.object(forKey: "audio.sonokeep.mobile.waveN.nightContour.v1"))
        XCTAssertNil(legacySuite.object(forKey: "audio.sonokeep.mobile.waveN.fineTrimDb.iPhone Speaker"))

        // EarMatch pins persist across controller re-initialization on the same App Group defaults.
        let pin = EarMatchNotchPin(frequencyHz: 6_800, gainDb: -4.0, q: 6.5, note: "Swept Sine")
        controller.earMatchPins = [pin]

        let staleLegacySuite = makeIsolatedDefaults()
        staleLegacySuite.set(-12.0, forKey: "audio.sonokeep.mobile.waveN.fineTrimDb.iPhone Speaker")
        let reloaded = MobilePlaybackController(
            database: db,
            engine: MobileAudioEngine(enableAudioSession: false),
            userDefaults: appGroupDefaults,
            legacyDefaults: staleLegacySuite,
            enableSystemIntegration: false
        )
        XCTAssertEqual(reloaded.nightContourSettings.referenceSPLdB, 81.0, accuracy: 0.01)
        XCTAssertEqual(reloaded.fineDigitalTrimDb, -4.5, accuracy: 0.01)
        XCTAssertEqual(reloaded.earMatchPins, [pin])
    }

    @MainActor
    func testApplySuggestedHeadroomAttenuationStartsFromNeutralDefaultsWhenStereoMatrixDisabled() throws {
        let db = try LibraryDatabase.inMemory()
        let engine = MobileAudioEngine(enableAudioSession: false)
        let controller = MobilePlaybackController(
            database: db,
            engine: engine,
            userDefaults: makeIsolatedDefaults(),
            legacyDefaults: nil,
            enableSystemIntegration: false
        )

        // Configure dormant non-neutral settings while Stereo Matrix is disabled.
        controller.stereoMatrixSettings = StereoMatrixSettings(
            isEnabled: false,
            balance: 0.45,
            monoDownmix: true,
            swapChannels: true,
            invertPolarityLeft: true,
            invertPolarityRight: true,
            stereoWidth: 1.4,
            headroomDb: -5.0
        )

        let applied = controller.applySuggestedHeadroomAttenuation(
            overrideMetrics: ClippingMetrics(
                clippedSampleCount: 64,
                peakLinear: 1.5,
                suggestedAttenuationDb: -3.5
            )
        )

        XCTAssertEqual(applied, -3.5, accuracy: 0.01)
        XCTAssertTrue(controller.stereoMatrixSettings.isEnabled)
        XCTAssertEqual(controller.stereoMatrixSettings.headroomDb, -3.5, accuracy: 0.01, "Must not stack onto inactive headroomDb")
        XCTAssertEqual(controller.stereoMatrixSettings.balance, 0.0, accuracy: 0.001)
        XCTAssertFalse(controller.stereoMatrixSettings.monoDownmix)
        XCTAssertFalse(controller.stereoMatrixSettings.swapChannels)
        XCTAssertFalse(controller.stereoMatrixSettings.invertPolarityLeft)
        XCTAssertFalse(controller.stereoMatrixSettings.invertPolarityRight)
        XCTAssertEqual(controller.stereoMatrixSettings.stereoWidth, 1.0, accuracy: 0.001)

        // Subsequent attenuation while enabled stacks cleanly onto active headroom.
        let stacked = controller.applySuggestedHeadroomAttenuation(
            overrideMetrics: ClippingMetrics(
                clippedSampleCount: 16,
                peakLinear: 1.26,
                suggestedAttenuationDb: -2.0
            )
        )
        XCTAssertEqual(stacked, -5.5, accuracy: 0.01)
        XCTAssertEqual(controller.stereoMatrixSettings.headroomDb, -5.5, accuracy: 0.01)
    }

    @MainActor
    func testMobileSyncManagerAlbumNoteMergeHandlesCaseVariantKeysAndPreservesNewerLocalNote() async throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }

        let db = try LibraryDatabase.inMemory()
        let notesStore = LocalAlbumNotesStore(storageURL: dir.appendingPathComponent("case-notes.json"))
        let syncManager = MobileSyncManager(
            database: db,
            stateDirectoryURL: dir.appendingPathComponent("case-sync-state", isDirectory: true),
            localPeerID: "iphone-case-test",
            observeAppLifecycle: false,
            albumNotesStore: notesStore
        )

        let tOlder = Date(timeIntervalSince1970: 1_760_000_000)
        let tOld = Date(timeIntervalSince1970: 1_760_005_000)
        let tNew = Date(timeIntervalSince1970: 1_760_010_000)
        let tNewest = Date(timeIntervalSince1970: 1_760_020_000)

        // Seed two case-variant keys for the same album in LocalAlbumNotesStore (previously crashed Dictionary(uniqueKeysWithValues:)).
        try await notesStore.save(
            albumKey: "Miles Davis|Kind of Blue",
            albumTitle: "Kind of Blue",
            albumArtist: "Miles Davis",
            note: "Older uppercase-key local note",
            updatedAt: tOld
        )
        try await notesStore.save(
            albumKey: "miles davis|kind of blue",
            albumTitle: "Kind of Blue",
            albumArtist: "Miles Davis",
            note: "Newer local note",
            updatedAt: tNew
        )

        // 1. Stale remote note with a third casing must NOT crash and must NOT clobber the newer local note.
        let staleRemote = SKS3SidecarBundle(
            originDeviceID: "mac-stale",
            albumNotes: [
                AlbumNoteRecord(
                    albumKey: "MILES DAVIS|KIND OF BLUE",
                    albumTitle: "Kind of Blue",
                    albumArtist: "Miles Davis",
                    note: "Stale remote note",
                    updatedAt: tOlder
                )
            ]
        )
        _ = try await syncManager.applyRemoteSidecarBundle(staleRemote)
        let preserved = await notesStore.note(forKey: "miles davis|kind of blue")
        XCTAssertEqual(preserved?.note, "Newer local note")

        // 2. Newer remote note with different casing must replace older case-variant keys without accumulating duplicates.
        let newerRemote = SKS3SidecarBundle(
            originDeviceID: "mac-fresh",
            albumNotes: [
                AlbumNoteRecord(
                    albumKey: "MILES DAVIS|KIND OF BLUE",
                    albumTitle: "Kind of Blue",
                    albumArtist: "Miles Davis",
                    note: "Newest authoritative pressing note",
                    updatedAt: tNewest
                )
            ]
        )
        _ = try await syncManager.applyRemoteSidecarBundle(newerRemote)
        let allAfter = await notesStore.allNotes()
        XCTAssertEqual(allAfter.count, 1, "Old case-variant duplicates must be removed when saving newer canonical note")
        XCTAssertEqual(allAfter.first?.albumKey, "MILES DAVIS|KIND OF BLUE")
        XCTAssertEqual(allAfter.first?.note, "Newest authoritative pressing note")
    }

    @MainActor
    func testStudioLinkViewerTokenTrackingAndHandoffGuard() async throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }

        let console = StudioLinkSessionController()
        let viewerA = UUID()
        let viewerB = UUID()

        XCTAssertTrue(console.activeViewerTokens.isEmpty)
        XCTAssertFalse(console.isHandingOff)

        // Multi-window viewer registration with per-viewer scene phase tracking.
        console.beginViewing(viewerID: viewerA, scenePhase: .active)
        console.beginViewing(viewerID: viewerB, scenePhase: .active)
        XCTAssertEqual(console.activeViewers, 2)
        XCTAssertEqual(console.activeViewerTokens, [viewerA, viewerB])
        XCTAssertEqual(console.activeSceneViewerTokens, [viewerA, viewerB])
        XCTAssertTrue(console.isSceneActive)

        // Backgrounding window B must NOT disable scene activity for window A.
        console.setScenePhase(.background, for: viewerB)
        XCTAssertEqual(console.activeSceneViewerTokens, [viewerA])
        XCTAssertTrue(console.isSceneActive)

        // Duplicate endViewing for window B is idempotent and never underflows window A.
        console.endViewing(viewerID: viewerB)
        console.endViewing(viewerID: viewerB)
        XCTAssertEqual(console.activeViewers, 1)
        XCTAssertEqual(console.activeViewerTokens, [viewerA])
        XCTAssertTrue(console.isSceneActive)

        // Backgrounding the last active viewer suspends polling immediately.
        console.setScenePhase(.background, for: viewerA)
        XCTAssertTrue(console.activeSceneViewerTokens.isEmpty)
        XCTAssertFalse(console.isSceneActive)
        XCTAssertFalse(console.isPollingActive)

        console.endViewing(viewerID: viewerA)
        XCTAssertEqual(console.activeViewers, 0)

        // Verify `isHandingOff` guards against re-entrant `sendQueueToMac` calls.
        let db = try LibraryDatabase.inMemory()
        let playback = MobilePlaybackController(
            database: db,
            engine: MobileAudioEngine(enableAudioSession: false),
            userDefaults: makeIsolatedDefaults(),
            legacyDefaults: nil,
            enableSystemIntegration: false
        )
        let syncManager = MobileSyncManager(
            database: db,
            stateDirectoryURL: dir.appendingPathComponent("sl-state", isDirectory: true),
            localPeerID: "ipad-sl",
            observeAppLifecycle: false
        )
        console.setHandingOffForTesting(true)
        XCTAssertTrue(console.isHandingOff)
        await console.sendQueueToMac(from: playback, syncManager: syncManager)
        XCTAssertNil(console.handoffStatus, "Re-entrant sendQueueToMac must exit immediately while isHandingOff is true")
        console.setHandingOffForTesting(false)
        XCTAssertFalse(console.isHandingOff)
    }

    @MainActor
    func testCarPlayInPlaceFolderBrowserPreservesSongsAtSectionLimitTwo() {
        let subTrack = Track(
            filePath: "/music/Mix/Disc2/sub.flac",
            format: .flac,
            title: "Subfolder Track",
            artists: ["Artist"],
            album: "Mix"
        )
        let directTrack1 = Track(
            filePath: "/music/Mix/song1.flac",
            format: .flac,
            title: "Direct Song 1",
            artists: ["Artist"],
            album: "Mix"
        )
        let directTrack2 = Track(
            filePath: "/music/Mix/song2.flac",
            format: .flac,
            title: "Direct Song 2",
            artists: ["Artist"],
            album: "Mix"
        )
        let subFolder = MobileFolderNode(
            id: "/music/Mix/Disc2",
            name: "Disc 2",
            path: "/music/Mix/Disc2",
            subfolders: [],
            tracks: [subTrack],
            totalTrackCount: 1
        )
        let mixedFolder = MobileFolderNode(
            id: "/music/Mix",
            name: "Mix",
            path: "/music/Mix",
            subfolders: [subFolder],
            tracks: [directTrack1, directTrack2],
            totalTrackCount: 3
        )

        let builder = CarPlayTemplateBuilder()
        let template = CPListTemplate(title: "Folders", sections: [])
        let browser = CarPlayTemplateBuilder.InPlaceFolderBrowser(
            template: template,
            builder: builder,
            rootTitle: "Folders",
            rootSubfolders: [mixedFolder],
            onPresentNowPlaying: {},
            itemLimit: 12,
            sectionLimit: 2,
            initialPath: [mixedFolder]
        )

        browser.renderCurrent(pageIndex: 0)

        XCTAssertLessThanOrEqual(template.sections.count, 2, "Must stay within CarPlay maximumSectionCount == 2")
        XCTAssertEqual(template.sections.count, 2)
        let renderedTitles = template.sections.flatMap { section in
            section.items.compactMap { ($0 as? CPListItem)?.text }
        }
        XCTAssertTrue(renderedTitles.contains("Back to Folders"))
        XCTAssertTrue(renderedTitles.contains("Play Folder"))
        XCTAssertTrue(renderedTitles.contains("Disc 2"))
        XCTAssertTrue(renderedTitles.contains("Direct Song 1"), "Songs must remain accessible when sectionLimit == 2")
        XCTAssertTrue(renderedTitles.contains("Direct Song 2"), "Songs must remain accessible when sectionLimit == 2")

        // Also verify sectionLimit == 1 collapses cleanly without dropping songs.
        let singleSectionTemplate = CPListTemplate(title: "Folders", sections: [])
        let singleSectionBrowser = CarPlayTemplateBuilder.InPlaceFolderBrowser(
            template: singleSectionTemplate,
            builder: builder,
            rootTitle: "Folders",
            rootSubfolders: [mixedFolder],
            onPresentNowPlaying: {},
            itemLimit: 12,
            sectionLimit: 1,
            initialPath: [mixedFolder]
        )
        singleSectionBrowser.renderCurrent(pageIndex: 0)
        XCTAssertEqual(singleSectionTemplate.sections.count, 1)
        let singleTitles = singleSectionTemplate.sections.flatMap { section in
            section.items.compactMap { ($0 as? CPListItem)?.text }
        }
        XCTAssertTrue(singleTitles.contains("Direct Song 1"))
        XCTAssertTrue(singleTitles.contains("Direct Song 2"))
    }
}

/// Answers music server requests from memory.
private final class StubMusicServer: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var reply: @Sendable (URL) -> (mime: String, body: Data) = { _ in ("text/plain", Data()) }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        guard let url = request.url else { return }
        let answer = Self.reply(url)
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": answer.mime])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: answer.body)
        client?.urlProtocolDidFinishLoading(self)
    }
}

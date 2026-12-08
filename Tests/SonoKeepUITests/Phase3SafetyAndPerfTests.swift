import Combine
import Foundation
import XCTest
@testable import SonoKeepCore
@testable import SonoKeepMetadata
@testable import SonoKeepIntegrations
@testable import SonoKeepUI

@MainActor
final class Phase3SafetyAndPerfTests: XCTestCase {
    private var tempDir: URL!
    private var cancellables: Set<AnyCancellable> = []

    override func setUp() async throws {
        cancellables.removeAll()
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("SonoKeepPhase3SafetyPerf-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        cancellables.removeAll()
        if let tempDir {
            try? FileManager.default.removeItem(at: tempDir)
        }
    }

    // MARK: - Helpers

    private func writeTaggedWAV(
        to url: URL,
        title: String,
        artist: String = "Test Artist",
        album: String = "Test Album",
        trackNumber: Int = 1
    ) throws {
        let sampleRate = 44_100
        let channels = 2
        let bitDepth = 16
        let frameCount = 2_205
        let blockAlign = channels * (bitDepth / 8)
        let dataSize = frameCount * blockAlign

        var wav = Data(capacity: 44 + dataSize)
        func appendU32(_ v: UInt32) { var le = v.littleEndian; wav.append(Data(bytes: &le, count: 4)) }
        func appendU16(_ v: UInt16) { var le = v.littleEndian; wav.append(Data(bytes: &le, count: 2)) }

        wav.append(contentsOf: "RIFF".utf8)
        appendU32(UInt32(36 + dataSize))
        wav.append(contentsOf: "WAVE".utf8)
        wav.append(contentsOf: "fmt ".utf8)
        appendU32(16)
        appendU16(1)
        appendU16(UInt16(channels))
        appendU32(UInt32(sampleRate))
        appendU32(UInt32(sampleRate * blockAlign))
        appendU16(UInt16(blockAlign))
        appendU16(UInt16(bitDepth))
        wav.append(contentsOf: "data".utf8)
        appendU32(UInt32(dataSize))
        wav.append(Data(count: dataSize))

        let track = Track(
            filePath: url.path,
            format: .wav,
            sampleRate: sampleRate,
            bitDepth: bitDepth,
            channels: channels,
            durationSeconds: 0.05,
            isLossless: true,
            title: title,
            artists: [artist],
            album: album,
            albumArtists: [artist],
            genres: ["Jazz"],
            trackNumber: trackNumber,
            discNumber: 1,
            year: 2024
        )
        let tagged = try MetadataIO.serializeUpdatedFile(
            originalData: wav,
            fileExtension: "wav",
            track: track,
            artworks: []
        )
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try tagged.write(to: url, options: .atomic)
    }

    // MARK: - H1: Virtualized (>10,000 tracks) Tag Undo & DB-Only Metadata Preservation

    func testH1_Virtualized10004TrackTagUndoReadOnlyAndSafeTagWritingPreservesDBMetadata() async throws {
        let appDataDir = tempDir.appendingPathComponent("AppDataH1", isDirectory: true)
        let audioDir = tempDir.appendingPathComponent("AudioH1", isDirectory: true)
        try FileManager.default.createDirectory(at: appDataDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: audioDir, withIntermediateDirectories: true)

        let wav1URL = audioDir.appendingPathComponent("track_ro.wav")
        let wav2URL = audioDir.appendingPathComponent("track_disk.wav")
        try writeTaggedWAV(to: wav1URL, title: "Original ReadOnly Title", artist: "Miles", album: "Blue", trackNumber: 1)
        try writeTaggedWAV(to: wav2URL, title: "Original Disk Title", artist: "Coltrane", album: "Love Supreme", trackNumber: 2)

        let state = AppState(
            appDataDirectory: appDataDir,
            inMemory: false,
            launchOverrides: LaunchOverrides(suppressOnboarding: true)
        )
        await state.bootstrap()
        defer {
            let db = state.database
            Task { await db.close() }
        }

        // Default virtualization threshold is 10,000; insert 10,004 tracks so virtualized mode activates naturally.
        XCTAssertEqual(state.virtualizationThreshold, 10_000)

        let fixedDateAdded = Date(timeIntervalSince1970: 1_700_000_123)
        let fixedLastPlayed = Date(timeIntervalSince1970: 1_700_500_456)
        let expectedWaveform: [Float] = [0.15, 0.45, 0.85, 0.30]

        var (readOnlyTrack, _) = try MetadataIO.readTrack(at: wav1URL, sourceID: nil)
        readOnlyTrack.dateAdded = fixedDateAdded
        readOnlyTrack.lastPlayed = fixedLastPlayed
        readOnlyTrack.playCount = 42
        readOnlyTrack.skipCount = 3
        readOnlyTrack.rating = 5
        readOnlyTrack.isLoved = true
        readOnlyTrack.dynamicRangeDR = 13
        readOnlyTrack.peakToLoudnessRatio = 14.25
        readOnlyTrack.waveformPeaks = expectedWaveform

        var (diskTrack, _) = try MetadataIO.readTrack(at: wav2URL, sourceID: nil)
        diskTrack.dateAdded = fixedDateAdded
        diskTrack.lastPlayed = fixedLastPlayed
        diskTrack.playCount = 77
        diskTrack.skipCount = 4
        diskTrack.rating = 4
        diskTrack.isLoved = true
        diskTrack.dynamicRangeDR = 12
        diskTrack.peakToLoudnessRatio = 13.75
        diskTrack.waveformPeaks = expectedWaveform

        var bulkTracks: [Track] = [readOnlyTrack, diskTrack]
        bulkTracks.reserveCapacity(10_004)
        for i in 0..<10_002 {
            bulkTracks.append(Track(
                filePath: "/VirtualLib/Album_\(i / 20)/Track_\(i).flac",
                fileSize: 10_000_000,
                format: .flac,
                sampleRate: 44_100,
                bitDepth: 16,
                durationSeconds: 180,
                isLossless: true,
                title: "Bulk Track \(i)",
                artists: ["Artist \(i % 100)"],
                album: "Album \(i / 20)",
                genres: ["Jazz"],
                trackNumber: (i % 20) + 1,
                year: 2000 + (i % 25)
            ))
        }
        try await state.database.upsertTracks(bulkTracks)
        await state.reloadTracksFromDatabase()

        XCTAssertTrue(state.isVirtualizedLibraryMode, "10,004 tracks must enter virtualized mode")
        XCTAssertTrue(state.allTracks.isEmpty, "Virtualized mode must keep allTracks empty")
        XCTAssertTrue(state.tracksByID.isEmpty, "Virtualized mode must keep tracksByID empty")
        XCTAssertEqual(state.libraryStats.totalTracks, 10_004)

        // Part A: Read-Only (Library Only) tag edit in virtualized mode records full snapshot and Undo restores cleanly
        state.preferences.tagWritePolicy = .neverModifyFiles
        var editedRO = readOnlyTrack
        editedRO.title = "Edited ReadOnly Title"
        let roCommit = await state.commitTagEdits(updatedTracks: [editedRO], operationName: "Rename ReadOnly Track")
        XCTAssertTrue(roCommit)

        let afterEditRO = try await state.database.fetchTrack(id: readOnlyTrack.id)
        XCTAssertEqual(afterEditRO?.title, "Edited ReadOnly Title")

        let roTx = try XCTUnwrap(state.tagTransactions.first)
        XCTAssertEqual(roTx.snapshots.count, 1, "Virtualized read-only edit MUST record a non-empty snapshot")
        XCTAssertEqual(roTx.snapshots.first?.previousTrack.title, "Original ReadOnly Title")
        XCTAssertEqual(roTx.snapshots.first?.previousTrack.playCount, 42)
        XCTAssertEqual(roTx.snapshots.first?.previousTrack.rating, 5)
        XCTAssertEqual(roTx.snapshots.first?.previousTrack.isLoved, true)

        let roRestored = await state.restoreTagTransaction(roTx)
        XCTAssertTrue(roRestored)

        let fetchedAfterUndoRO = try await state.database.fetchTrack(id: readOnlyTrack.id)
        let afterUndoRO = try XCTUnwrap(fetchedAfterUndoRO)
        XCTAssertEqual(afterUndoRO.title, "Original ReadOnly Title")
        XCTAssertEqual(afterUndoRO.playCount, 42)
        XCTAssertEqual(afterUndoRO.skipCount, 3)
        XCTAssertEqual(afterUndoRO.rating, 5)
        XCTAssertTrue(afterUndoRO.isLoved)
        XCTAssertEqual(afterUndoRO.dynamicRangeDR, 13)
        XCTAssertEqual(afterUndoRO.waveformPeaks, expectedWaveform)
        XCTAssertEqual(afterUndoRO.dateAdded.timeIntervalSince1970, fixedDateAdded.timeIntervalSince1970, accuracy: 0.01)

        // Part B: Safe Tag Writing (disk write) in virtualized mode + Undo preserves ALL DB-only metadata!
        state.preferences.tagWritePolicy = .canWriteTags
        var editedDisk = diskTrack
        editedDisk.title = "Edited On Disk Title"
        let diskCommit = await state.commitTagEdits(updatedTracks: [editedDisk], operationName: "Rename Disk Track")
        XCTAssertTrue(diskCommit)

        let (onDiskAfterEdit, _) = try MetadataIO.readTrack(at: wav2URL, sourceID: nil)
        XCTAssertEqual(onDiskAfterEdit.title, "Edited On Disk Title")

        let diskTx = try XCTUnwrap(state.tagTransactions.first)
        XCTAssertEqual(diskTx.snapshots.count, 1)
        XCTAssertTrue(diskTx.modifiedFilesOnDisk)
        XCTAssertEqual(diskTx.snapshots.first?.previousTrack.playCount, 77)
        XCTAssertEqual(diskTx.snapshots.first?.previousTrack.rating, 4)
        XCTAssertEqual(diskTx.snapshots.first?.previousTrack.isLoved, true)
        XCTAssertEqual(diskTx.snapshots.first?.previousTrack.dynamicRangeDR, 12)
        XCTAssertEqual(diskTx.snapshots.first?.previousTrack.waveformPeaks, expectedWaveform)

        let diskRestored = await state.restoreTagTransaction(diskTx)
        XCTAssertTrue(diskRestored)

        let (onDiskAfterUndo, _) = try MetadataIO.readTrack(at: wav2URL, sourceID: nil)
        XCTAssertEqual(onDiskAfterUndo.title, "Original Disk Title", "On-disk tag must be restored on undo")

        let fetchedAfterUndoDisk = try await state.database.fetchTrack(id: diskTrack.id)
        let dbAfterUndo = try XCTUnwrap(fetchedAfterUndoDisk)
        XCTAssertEqual(dbAfterUndo.title, "Original Disk Title")
        XCTAssertEqual(dbAfterUndo.playCount, 77, "Undo must preserve playCount in virtualized mode")
        XCTAssertEqual(dbAfterUndo.skipCount, 4, "Undo must preserve skipCount in virtualized mode")
        XCTAssertEqual(dbAfterUndo.rating, 4, "Undo must preserve rating in virtualized mode")
        XCTAssertTrue(dbAfterUndo.isLoved, "Undo must preserve isLoved in virtualized mode")
        XCTAssertEqual(dbAfterUndo.dynamicRangeDR, 12, "Undo must preserve dynamicRangeDR in virtualized mode")
        XCTAssertEqual(dbAfterUndo.peakToLoudnessRatio ?? 0, 13.75, accuracy: 0.01)
        XCTAssertEqual(dbAfterUndo.waveformPeaks, expectedWaveform, "Undo must preserve waveformPeaks in virtualized mode")
        XCTAssertEqual(dbAfterUndo.dateAdded.timeIntervalSince1970, fixedDateAdded.timeIntervalSince1970, accuracy: 0.01)
    }

    // MARK: - H2: Mid-Scan External Drive Disconnect

    func testH2_MidScanDriveDisconnectPreservesExistingTracksAndWarnsUser() async throws {
        let appDataDir = tempDir.appendingPathComponent("AppDataH2", isDirectory: true)
        let driveDir = tempDir.appendingPathComponent("ExternalUSBDrive", isDirectory: true)
        try FileManager.default.createDirectory(at: appDataDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: driveDir, withIntermediateDirectories: true)

        // Seed 5 initial tracks on the external drive
        for i in 1...5 {
            let wav = driveDir.appendingPathComponent("0\(i)_Existing.wav")
            try writeTaggedWAV(to: wav, title: "Existing \(i)", trackNumber: i)
        }

        let state = AppState(
            appDataDirectory: appDataDir,
            inMemory: false,
            launchOverrides: LaunchOverrides(suppressOnboarding: true)
        )
        await state.bootstrap()
        defer {
            let db = state.database
            Task { await db.close() }
        }

        let source = LibrarySource(
            name: "ExternalUSBDrive",
            rootPath: driveDir.path,
            isExternal: true,
            isOnline: true
        )
        try await state.database.upsertSource(source)
        state.sources = try await state.database.fetchSources()

        // Initial scan succeeds cleanly
        await state.scanSource(source)
        XCTAssertEqual(state.toast?.title, "Scan Complete")
        XCTAssertEqual(state.toast?.isError, false)

        let baselineTracks = try await state.database.fetchAllTracks()
        XCTAssertEqual(baselineTracks.count, 5)
        XCTAssertTrue(baselineTracks.allSatisfy { !$0.isOffline })

        // Add 5 new tracks so rescan will publish a first streaming batch and continue scanning
        for i in 6...10 {
            let wav = driveDir.appendingPathComponent("\(String(format: "%02d", i))_NewTrack.wav")
            try writeTaggedWAV(to: wav, title: "New Track \(i)", trackNumber: i)
        }

        // Simulate the external drive disappearing mid-scan as soon as the first batch publishes!
        var didUnplugDrive = false
        state.$libraryDataRevision
            .dropFirst()
            .sink { _ in
                if !didUnplugDrive {
                    didUnplugDrive = true
                    try? FileManager.default.removeItem(at: driveDir)
                }
            }
            .store(in: &cancellables)

        let fastStream = ScanStreamingConfiguration(
            firstBatchSize: 1,
            subsequentBatchSize: 1,
            uiRefreshThrottleSeconds: 0.0
        )
        await state.scanSource(source, isMacAppStore: AppDistribution.isMacAppStore, streamingConfig: fastStream)

        XCTAssertTrue(didUnplugDrive, "Test hook should have removed the drive directory mid-scan")
        XCTAssertNotEqual(state.toast?.title, "Scan Complete", "Mid-scan disconnect must NEVER report green Scan Complete")
        XCTAssertEqual(state.toast?.title, "Drive Disconnected")
        XCTAssertEqual(state.toast?.isError, true, "Drive Disconnected toast must be a warning/error toast")
        XCTAssertTrue(state.toast?.detail?.localizedCaseInsensitiveContains("removed") == true)

        // Source must be persisted with isOnline == false
        let persistedSources = try await state.database.fetchSources()
        let persistedSource = try XCTUnwrap(persistedSources.first(where: { $0.id == source.id }))
        XCTAssertFalse(persistedSource.isOnline, "Disconnected source must be persisted with isOnline = false")

        // Previously indexed tracks must NOT be erroneously marked offline as deleted/missing
        let tracksAfterDisconnect = try await state.database.fetchAllTracks()
        let baselineIDs = Set(baselineTracks.map(\.id))
        let survivingBaseline = tracksAfterDisconnect.filter { baselineIDs.contains($0.id) }
        XCTAssertEqual(survivingBaseline.count, 5)
        XCTAssertTrue(
            survivingBaseline.allSatisfy { !$0.isOffline },
            "Mid-scan drive vanish must NOT erroneously mark existing tracks offline"
        )
    }

    // MARK: - M1: Portable Sync Crash Recovery & Stale Temp File Sweep

    func testM1_PortableSyncSweepsStaleTempsAndResumesAfter8TrackCrashWithoutDuplicates() async throws {
        let srcDir = tempDir.appendingPathComponent("SyncSourceM1", isDirectory: true)
        let liveDestDir = tempDir.appendingPathComponent("SyncLiveDestM1", isDirectory: true)
        let crashedDriveDir = tempDir.appendingPathComponent("SyncCrashedDriveM1", isDirectory: true)
        try FileManager.default.createDirectory(at: srcDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: liveDestDir, withIntermediateDirectories: true)

        var tracks: [Track] = []
        for i in 1...12 {
            let fileURL = srcDir.appendingPathComponent("\(String(format: "%02d", i))_Song.wav")
            try writeTaggedWAV(
                to: fileURL,
                title: "Song \(String(format: "%02d", i))",
                artist: "SyncArtist",
                album: "SyncAlbum",
                trackNumber: i
            )
            let (track, _) = try MetadataIO.readTrack(at: fileURL, sourceID: nil)
            tracks.append(track)
        }

        let engine = PortableFolderSyncEngine()
        let profile = PortableSyncProfile.defaultProfile(
            for: .usbDrive,
            name: "TestUSB",
            destinationURL: liveDestDir
        )
        let initialPlan = engine.planSync(
            profile: profile,
            tracks: tracks,
            playlists: [],
            destinationURL: liveDestDir
        )
        XCTAssertEqual(initialPlan.copyCount, 12)

        // Capture the EXACT live filesystem state right after track 8 is committed —
        // BEFORE executeSync finishes and BEFORE its `defer` block ever runs (simulating SIGKILL / power loss).
        let fm = FileManager.default
        let snapshotBox = LockedFlag()
        _ = try await engine.executeSync(
            plan: initialPlan,
            profile: profile,
            destinationURL: liveDestDir,
            progress: { step, _, _ in
                if step == 8 && snapshotBox.claimOnce() {
                    try? FileManager.default.copyItem(at: liveDestDir, to: crashedDriveDir)
                }
            }
        )
        XCTAssertTrue(snapshotBox.wasClaimed, "Should have captured live crash snapshot at track 8")

        // Plant a leftover `.sksync.tmp.*` temp file AND unrelated user files in the crashed drive!
        let albumSubdir = crashedDriveDir.appendingPathComponent("Music/SyncArtist/SyncAlbum", isDirectory: true)
        let leftoverTmpURL = albumSubdir.appendingPathComponent(".sksync.tmp.\(UUID().uuidString).wav")
        let rootLeftoverTmpURL = crashedDriveDir.appendingPathComponent(".sksync.tmp.\(UUID().uuidString).flac")
        let userFileURL = crashedDriveDir.appendingPathComponent("MyImportantNotes.txt")
        let userDotfileURL = crashedDriveDir.appendingPathComponent(".my-user-settings")
        try Data("partial-crash-garbage".utf8).write(to: leftoverTmpURL)
        try Data("root-crash-garbage".utf8).write(to: rootLeftoverTmpURL)
        try Data("do not touch my notes".utf8).write(to: userFileURL)
        try Data("keep user dotfile".utf8).write(to: userDotfileURL)

        // Resume sync on the crashed drive!
        var resumeProfile = profile
        resumeProfile.destinationPath = crashedDriveDir.path

        let resumePlan = engine.planSync(
            profile: resumeProfile,
            tracks: tracks,
            playlists: [],
            destinationURL: crashedDriveDir
        )
        XCTAssertEqual(resumePlan.skipCount, 8, "All 8 tracks committed before crash must be recovered from checkpoint + journal")
        XCTAssertEqual(resumePlan.copyCount, 4, "Only the remaining 4 tracks should need copying on resume")

        let resumeReport = try await engine.executeSync(
            plan: resumePlan,
            profile: resumeProfile,
            destinationURL: crashedDriveDir
        )
        XCTAssertEqual(resumeReport.skippedCount, 8)
        XCTAssertEqual(resumeReport.copiedCount, 4)

        // Verify stale `.sksync.tmp.*` files were swept and unrelated user files were untouched
        XCTAssertFalse(fm.fileExists(atPath: leftoverTmpURL.path), "Leftover nested .sksync.tmp.* must be swept")
        XCTAssertFalse(fm.fileExists(atPath: rootLeftoverTmpURL.path), "Leftover root .sksync.tmp.* must be swept")
        XCTAssertEqual(try String(contentsOf: userFileURL), "do not touch my notes", "Unrelated user file must stay untouched")
        XCTAssertEqual(try String(contentsOf: userDotfileURL), "keep user dotfile", "Unrelated user dotfile must stay untouched")

        // Verify ZERO " (2)" duplicate files exist anywhere on the drive and all 12 songs exist cleanly
        let albumFiles = try fm.contentsOfDirectory(atPath: albumSubdir.path)
        let wavFiles = albumFiles.filter { $0.hasSuffix(".wav") }
        let duplicates = wavFiles.filter { $0.contains(" (2)") }
        let remainingTmps = albumFiles.filter { $0.hasPrefix(".sksync.tmp.") }
        XCTAssertTrue(duplicates.isEmpty, "Crash resume must produce ZERO ' (2)' duplicates, found: \(duplicates)")
        XCTAssertTrue(remainingTmps.isEmpty, "No .sksync.tmp.* files should remain, found: \(remainingTmps)")
        XCTAssertEqual(wavFiles.count, 12, "All 12 unique tracks must exist cleanly on disk")

        // Verify recovery journal was compacted cleanly after final atomic manifest write
        let finalManifest = try XCTUnwrap(engine.readManifest(at: crashedDriveDir))
        XCTAssertEqual(finalManifest.entries.count, 12)
        XCTAssertFalse(
            fm.fileExists(atPath: crashedDriveDir.appendingPathComponent(PortableSyncManifest.journalFilename).path),
            "Recovery journal should be compacted after final manifest write"
        )
    }

    // MARK: - M3: CJK Search Accuracy, Speed, and Single-Pass Count Caching

    func testM3_CJKSearchAccuracySpeedAndSinglePassCountCache() async throws {
        let dbURL = tempDir.appendingPathComponent("cjk_perf.sqlite")
        let db = try LibraryDatabase(url: dbURL)
        defer { Task { await db.close() } }

        let sourceA = LibrarySource(name: "MainLibrary", rootPath: "/Music/Main")
        let sourceB = LibrarySource(name: "JapanArchive", rootPath: "/Music/JP")
        try await db.upsertSource(sourceA)
        try await db.upsertSource(sourceB)

        // Seed 25,000 tracks (mostly English/ASCII) plus targeted Japanese, Chinese, and Korean tracks
        let totalBulk = 25_000
        let batchSize = 2_500
        var inserted = 0
        while inserted < totalBulk {
            var batch: [Track] = []
            batch.reserveCapacity(batchSize)
            let end = min(inserted + batchSize, totalBulk)
            for i in inserted..<end {
                batch.append(Track(
                    sourceID: sourceA.id,
                    filePath: "/Music/Main/Album_\(i / 25)/Track_\(i).flac",
                    fileSize: 15_000_000,
                    format: .flac,
                    sampleRate: 44_100,
                    bitDepth: 16,
                    durationSeconds: 210,
                    isLossless: true,
                    title: "Standard English Composition \(i)",
                    artists: ["Western Artist \(i % 200)"],
                    album: "Western Collection \(i / 25)",
                    albumArtists: ["Western Artist \(i % 200)"],
                    genres: [i % 2 == 0 ? "Jazz" : "Classical"],
                    trackNumber: (i % 25) + 1,
                    year: 1980 + (i % 45),
                    composers: ["Composer \(i % 50)"]
                ))
            }
            try await db.upsertTracks(batch)
            inserted = end
        }

        // Insert 24 CJK tracks spanning title, artist, album, genre, composer, Korean Hangul, and sourceB
        var cjkTracks: [Track] = []
        for i in 0..<10 {
            cjkTracks.append(Track(
                sourceID: i < 5 ? sourceA.id : sourceB.id,
                filePath: "/Music/JP/Tokyo_\(i).flac",
                format: .flac,
                sampleRate: 96_000,
                bitDepth: 24,
                durationSeconds: 240,
                isLossless: true,
                isHiRes: true,
                title: "東京の夜 \(i)",
                artists: ["宇多田ヒカル"],
                album: "初恋",
                albumArtists: ["宇多田ヒカル"],
                genres: ["邦楽"],
                trackNumber: i + 1,
                year: i < 5 ? 2024 : 2020,
                composers: ["久石譲"]
            ))
        }
        for i in 0..<6 {
            cjkTracks.append(Track(
                sourceID: sourceB.id,
                filePath: "/Music/JP/Sakamoto_\(i).flac",
                format: .flac,
                durationSeconds: 300,
                isLossless: true,
                title: "戦場のメリークリスマス \(i)",
                artists: ["坂本龍一"],
                album: "千のナイフ",
                albumArtists: ["坂本龍一"],
                genres: ["現代音楽"],
                trackNumber: i + 1,
                year: 1983,
                composers: ["坂本龍一"]
            ))
        }
        for i in 0..<8 {
            cjkTracks.append(Track(
                sourceID: sourceA.id,
                filePath: "/Music/KR/Seoul_\(i).flac",
                format: .flac,
                durationSeconds: 200,
                isLossless: true,
                title: "사랑해 \(i)",
                artists: ["아이유"],
                album: "서울의 밤",
                albumArtists: ["아이유"],
                genres: ["케이팝"],
                trackNumber: i + 1,
                year: 2022
            ))
        }
        try await db.upsertTracks(cjkTracks)

        // Verify SQL LIKE pre-filter is extracted for CJK queries
        XCTAssertNotNil(SearchQueryParser.parse("東京").sqlLikePrefilter())
        XCTAssertNotNil(SearchQueryParser.parse("artist:坂本龍一").sqlLikePrefilter())
        XCTAssertNotNil(SearchQueryParser.parse("東京 OR 사랑해").sqlLikePrefilter())

        let store = VirtualizedTrackStore(database: db, pageSize: 250, maxCachedPages: 8)

        // 1. Free-text CJK search: verify single-pass count population + fast latency
        XCTAssertNil(store.cachedCount(matching: "東京"))
        let t0 = CFAbsoluteTimeGetCurrent()
        let tokyoPage = try await store.fetchPage(offset: 0, limit: 250, query: "東京")
        let cachedCountImmediatelyAfterFetch = store.cachedCount(matching: "東京")
        let tokyoCount = try await store.count(matching: "東京")
        let elapsedMs = (CFAbsoluteTimeGetCurrent() - t0) * 1000.0

        XCTAssertEqual(tokyoPage.count, 10)
        XCTAssertEqual(
            cachedCountImmediatelyAfterFetch,
            10,
            "fetchPage for exactFallback MUST populate cachedCount in the same pass to avoid a second table scan"
        )
        XCTAssertEqual(tokyoCount, 10)
        XCTAssertLessThan(elapsedMs, 1500.0, "SQL LIKE pre-filtered CJK search + cached count across 25k tracks should be fast (got \(elapsedMs) ms)")
        print(String(format: "[METRIC] M3 CJK 25k search+count ('東京'): %.2f ms (hits=%d)", elapsedMs, tokyoCount))

        // 2. Field-scoped CJK queries
        let artistRows = try await store.fetchPage(offset: 0, limit: 50, query: "artist:坂本龍一")
        XCTAssertEqual(artistRows.count, 6)
        XCTAssertEqual(store.cachedCount(matching: "artist:坂本龍一"), 6)

        let composerRows = try await store.fetchPage(offset: 0, limit: 50, query: "composer:久石譲")
        XCTAssertEqual(composerRows.count, 10)
        XCTAssertEqual(store.cachedCount(matching: "composer:久石譲"), 10)

        // 3. Compound CJK + numeric filter & OR query
        let compoundRows = try await store.fetchPage(offset: 0, limit: 50, query: "東京 year:2024")
        XCTAssertEqual(compoundRows.count, 5)
        XCTAssertEqual(store.cachedCount(matching: "東京 year:2024"), 5)

        let orRows = try await store.fetchPage(offset: 0, limit: 50, query: "東京 OR 사랑해")
        XCTAssertEqual(orRows.count, 18)
        XCTAssertEqual(store.cachedCount(matching: "東京 OR 사랑해"), 18)

        // 4. Source-scoped CJK query
        let scopedRows = try await store.fetchPage(offset: 0, limit: 50, query: "東京", sourceID: sourceB.id)
        XCTAssertEqual(scopedRows.count, 5)
        XCTAssertEqual(store.cachedCount(matching: "東京", sourceID: sourceB.id), 5)

        // 5. Zero-match CJK query still caches count == 0 in one pass
        let emptyRows = try await store.fetchPage(offset: 0, limit: 50, query: "存在しない曲名")
        XCTAssertTrue(emptyRows.isEmpty)
        XCTAssertEqual(store.cachedCount(matching: "存在しない曲名"), 0)
    }
}

private final class LockedFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var claimed = false

    var wasClaimed: Bool {
        lock.lock()
        defer { lock.unlock() }
        return claimed
    }

    func claimOnce() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if claimed { return false }
        claimed = true
        return true
    }
}

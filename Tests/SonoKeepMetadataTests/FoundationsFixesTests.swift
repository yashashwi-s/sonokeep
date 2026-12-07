import XCTest
@testable import SonoKeepCore
@testable import SonoKeepMetadata

final class FoundationsFixesTests: XCTestCase {

    private var tempDir: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        tempDir = try TestAudioFixtures.makeTempDirectory(prefix: "FoundationsFixesTests")
    }

    override func tearDownWithError() throws {
        if let tempDir {
            try? FileManager.default.removeItem(at: tempDir)
        }
        try super.tearDownWithError()
    }

    // MARK: - Helpers

    private func deterministicRandomBytes(count: Int, seed: UInt64) -> Data {
        var state = seed == 0 ? 0x9E37_79B9_7F4A_7C15 : seed
        var bytes = [UInt8](repeating: 0, count: count)
        for i in 0..<count {
            state ^= state << 13
            state ^= state >> 7
            state ^= state << 17
            bytes[i] = UInt8(truncatingIfNeeded: state)
        }
        return Data(bytes)
    }

    // MARK: - 1. Pre-Batch Undo Persistence & Mid-Batch Crash Recovery

    func testPreBatchUndoPersistenceAndMidBatchCrashRecovery() throws {
        let snapsDir = tempDir.appendingPathComponent("TagSnapshots", isDirectory: true)
        let writer = SafeTagWriter(snapshotDirectory: snapsDir, backupMode: .tagRegionOnly)

        let wav1 = tempDir.appendingPathComponent("01_one.wav")
        let wav2 = tempDir.appendingPathComponent("02_two.wav")
        let wav3 = tempDir.appendingPathComponent("03_three.wav")
        try TestAudioFixtures.writeSineWAV(to: wav1, durationSeconds: 0.25)
        try TestAudioFixtures.writeSineWAV(to: wav2, durationSeconds: 0.25)
        try TestAudioFixtures.writeSineWAV(to: wav3, durationSeconds: 0.25)

        let preHash1 = try MetadataIO.computeFileSHA256(at: wav1)
        let preHash2 = try MetadataIO.computeFileSHA256(at: wav2)
        let preHash3 = try MetadataIO.computeFileSHA256(at: wav3)

        let (orig1, _) = try MetadataIO.readTrack(at: wav1)
        let (orig2, _) = try MetadataIO.readTrack(at: wav2)
        let (orig3, _) = try MetadataIO.readTrack(at: wav3)

        var edit1 = orig1; edit1.title = "Batch Track One"
        var edit2 = orig2; edit2.title = "Batch Track Two"
        var edit3 = orig3; edit3.title = "Batch Track Three"

        let txID = UUID()
        let manifestURL = writer.transactionManifestURL(for: txID)
        let recoveryCopyDir = tempDir.appendingPathComponent("CrashRecoverySnaps", isDirectory: true)

        final class ProgressCapture: @unchecked Sendable {
            var progressSnapshotCounts: [Int] = []
            var sawPreLoopManifestOnDisk = false
            var recoveredMidBatchTx: TagEditTransaction?
        }
        let capture = ProgressCapture()

        _ = try writer.writeTracks(
            [edit1, edit2, edit3],
            policy: .canWriteTags,
            operationName: "Durable Batch Edit",
            transactionID: txID,
            onTransactionPersisted: { tx in
                capture.progressSnapshotCounts.append(tx.snapshots.count)
                if tx.snapshots.isEmpty {
                    // MUST already be persisted on disk BEFORE the first audio file is written!
                    capture.sawPreLoopManifestOnDisk = FileManager.default.fileExists(atPath: manifestURL.path)
                }
                if tx.snapshots.count == 2 {
                    // Simulate mid-batch crash recovery from on-disk transaction.json + O(1) snapshots.wal.jsonl
                    capture.recoveredMidBatchTx = writer.loadPersistedTransaction(id: txID)
                }
            }
        )

        XCTAssertTrue(capture.sawPreLoopManifestOnDisk, "Transaction manifest must be persisted to disk BEFORE the batch write loop starts")
        XCTAssertEqual(capture.progressSnapshotCounts, [0, 1, 2, 3], "Manifest + WAL must update durably pre-batch and for every single file")

        let recoveredMidBatch = try XCTUnwrap(capture.recoveredMidBatchTx)
        XCTAssertEqual(recoveredMidBatch.id, txID)
        XCTAssertEqual(recoveredMidBatch.snapshots.count, 2)
        XCTAssertFalse(recoveredMidBatch.isRestored)
        for snap in recoveredMidBatch.snapshots {
            let backupPath = try XCTUnwrap(snap.rawTagBackupPath)
            XCTAssertTrue(FileManager.default.fileExists(atPath: backupPath), "Per-file .sktagbak must exist on disk at manifest persistence time")
        }

        // Verify loading persisted transactions from disk recovers the full batch and rolls back byte-identically
        try FileManager.default.createDirectory(at: recoveryCopyDir, withIntermediateDirectories: true)
        let persisted = writer.loadPersistedTransactions()
        let loaded = try XCTUnwrap(persisted.first { $0.id == txID })
        XCTAssertEqual(loaded.snapshots.count, 3)

        _ = try writer.restoreTransaction(loaded, policy: .canWriteTags)
        XCTAssertEqual(try MetadataIO.computeFileSHA256(at: wav1), preHash1)
        XCTAssertEqual(try MetadataIO.computeFileSHA256(at: wav2), preHash2)
        XCTAssertEqual(try MetadataIO.computeFileSHA256(at: wav3), preHash3)
        XCTAssertEqual(writer.loadPersistedTransaction(id: txID)?.isRestored, true)
    }

    // MARK: - 1b. Startup Temp-File Sweeper

    func testStartupTempFileSweeperCleansAtomicTempFilesWithoutTouchingAudio() throws {
        let managedDir = tempDir.appendingPathComponent("ManagedLibrary", isDirectory: true)
        let albumDir = managedDir.appendingPathComponent("Miles Davis", isDirectory: true)
        let snapDir = tempDir.appendingPathComponent("Snapshots", isDirectory: true)
        let txDir = snapDir.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: albumDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: txDir, withIntermediateDirectories: true)

        // Real audio files and real rollback snapshots MUST NOT be touched
        let audioFile = albumDir.appendingPathComponent("01 So What.wav")
        try TestAudioFixtures.writeSineWAV(to: audioFile, durationSeconds: 0.1)
        let audioHash = try MetadataIO.computeFileSHA256(at: audioFile)

        let hiddenAudio = albumDir.appendingPathComponent(".backup_track.mp3")
        try Data("not a temp file".utf8).write(to: hiddenAudio)

        let snapBackup = txDir.appendingPathComponent("\(UUID().uuidString).sktagbak")
        try Data("SKTB-valid-snapshot".utf8).write(to: snapBackup)

        let txManifest = txDir.appendingPathComponent("transaction.json")
        try Data("{}".utf8).write(to: txManifest)

        // Leftover atomic temp files across all SonoKeep temp patterns MUST be swept
        // (Note: .sk-undo- / .sk-case-swap- intermediates are protected by Stop-Ship #2 and recovered rather than deleted!)
        let leftoverTempFiles: [URL] = [
            albumDir.appendingPathComponent("partial.sktmp"),
            albumDir.appendingPathComponent(".01 So What.wav.sk-tmp-\(UUID().uuidString).sktmp"),
            albumDir.appendingPathComponent(".01 So What.wav.sk-tmp-\(UUID().uuidString)"),
            albumDir.appendingPathComponent(".01 So What.wav.sk-restore-\(UUID().uuidString)"),
            albumDir.appendingPathComponent(".01 So What.flac.tmp-\(UUID().uuidString)"),
            txDir.appendingPathComponent(".transaction.json.sk-tmp-\(UUID().uuidString).sktmp")
        ]
        for url in leftoverTempFiles {
            try Data("leftover atomic temp".utf8).write(to: url)
        }
        let caseSwapProtected = albumDir.appendingPathComponent(".02 Orphaned.wav.sk-undo-\(UUID().uuidString)")
        try Data("live-song-bytes".utf8).write(to: caseSwapProtected)

        let writer = SafeTagWriter(snapshotDirectory: snapDir)
        let removed = writer.sweepLeftoverTempFiles(managedDirectories: [managedDir])
        XCTAssertEqual(removed, leftoverTempFiles.count)

        for url in leftoverTempFiles {
            XCTAssertFalse(FileManager.default.fileExists(atPath: url.path), "Expected temp file \(url.lastPathComponent) to be swept")
        }
        let recoveredCaseSwap = albumDir.appendingPathComponent("02 Orphaned.wav")
        XCTAssertTrue(FileManager.default.fileExists(atPath: recoveredCaseSwap.path), "Case-swap intermediate must be recovered rather than deleted")
        XCTAssertEqual(try Data(contentsOf: recoveredCaseSwap), Data("live-song-bytes".utf8))

        // User audio files and valid rollback snapshots must remain 100% intact
        XCTAssertEqual(try MetadataIO.computeFileSHA256(at: audioFile), audioHash)
        XCTAssertTrue(FileManager.default.fileExists(atPath: hiddenAudio.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: snapBackup.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: txManifest.path))
    }

    // MARK: - 5. Byte-Identical SHA-256 Rollback for M4A, WAV, and AIFF

    func testByteIdenticalRollbackForM4AWAVAndAIFF() throws {
        let baseWAV = tempDir.appendingPathComponent("source.wav")
        try TestAudioFixtures.writeSineWAV(to: baseWAV, durationSeconds: 0.4)

        let coverJPEG = try TestAudioFixtures.makeTestImage(width: 400, height: 400, format: .jpeg)
        let largeCover = EmbeddedArtwork(
            kind: .frontCover,
            mimeType: "image/jpeg",
            description: "Front",
            width: 400,
            height: 400,
            data: coverJPEG
        )

        // Build real test fixtures covering every tricky container layout:
        // 1. M4A AAC faststart (moov BEFORE mdat -> stco offsets MUST shift when moov grows/shrinks!)
        let m4aFastStart = tempDir.appendingPathComponent("aac_faststart.m4a")
        try TestAudioFixtures.encodeWithFFmpeg(
            inputWAV: baseWAV,
            outputURL: m4aFastStart,
            extraArgs: ["-c:a", "aac", "-b:a", "192k", "-movflags", "+faststart", "-metadata", "title=Initial FastStart", "-metadata", "artist=Miles Davis"]
        )

        // 2. M4A AAC default (moov AFTER mdat)
        let m4aMoovAfter = tempDir.appendingPathComponent("aac_moo_after.m4a")
        try TestAudioFixtures.encodeWithFFmpeg(
            inputWAV: baseWAV,
            outputURL: m4aMoovAfter,
            extraArgs: ["-c:a", "aac", "-b:a", "192k", "-metadata", "title=Initial MoovAfter"]
        )

        // 3. M4A ALAC faststart (lossless + moov before mdat)
        let m4aALAC = tempDir.appendingPathComponent("alac_faststart.m4a")
        try TestAudioFixtures.encodeWithFFmpeg(
            inputWAV: baseWAV,
            outputURL: m4aALAC,
            extraArgs: ["-c:a", "alac", "-movflags", "+faststart", "-metadata", "title=Initial ALAC"]
        )

        // 4. WAV encoded via ffmpeg with pre-data LIST/INFO chunk!
        let wavFFmpeg = tempDir.appendingPathComponent("ffmpeg_pre_data_tags.wav")
        try TestAudioFixtures.encodeWithFFmpeg(
            inputWAV: baseWAV,
            outputURL: wavFFmpeg,
            extraArgs: ["-c:a", "pcm_s16le", "-metadata", "title=FFmpeg PreData", "-metadata", "artist=Bill Evans"]
        )

        // 5. Raw untagged WAV (tests adding big tags then shrinking back to zero tags)
        let wavUntagged = tempDir.appendingPathComponent("untagged.wav")
        try TestAudioFixtures.writeSineWAV(to: wavUntagged, durationSeconds: 0.3)

        // 6. AIFF encoded via ffmpeg (puts NAME/AUTH before SSND!)
        let aiffFFmpeg = tempDir.appendingPathComponent("ffmpeg_pre_ssnd_tags.aiff")
        try TestAudioFixtures.encodeWithFFmpeg(
            inputWAV: baseWAV,
            outputURL: aiffFFmpeg,
            extraArgs: ["-c:a", "pcm_s16be", "-metadata", "title=AIFF PreSSND", "-metadata", "artist=Glenn Gould"]
        )

        // 7. Raw untagged AIFF
        let aiffUntagged = tempDir.appendingPathComponent("untagged.aiff")
        try TestAudioFixtures.encodeWithFFmpeg(
            inputWAV: baseWAV,
            outputURL: aiffUntagged,
            extraArgs: ["-c:a", "pcm_s16be", "-map_metadata", "-1"]
        )

        let writer = SafeTagWriter(
            snapshotDirectory: tempDir.appendingPathComponent("ByteExactSnaps"),
            backupMode: .tagRegionOnly
        )

        let fixtures = [m4aFastStart, m4aMoovAfter, m4aALAC, wavFFmpeg, wavUntagged, aiffFFmpeg, aiffUntagged]

        for url in fixtures {
            let preEditSHA256 = try MetadataIO.computeFileSHA256(at: url)
            let (origTrack, _) = try MetadataIO.readTrack(at: url)

            // Phase A: Tag GROWTH (long metadata + large embedded cover art -> shifts moov/stco & RIFF/FORM chunks!)
            var grown = origTrack
            grown.title = "Grown Tag Title " + String(repeating: "A", count: 400)
            grown.artists = ["Primary Artist", "Featured Guest Artist"]
            grown.album = "Expanded Box Set Edition " + String(repeating: "B", count: 200)
            grown.comment = String(repeating: "Long comment payload. ", count: 100)
            grown.lyricsPlain = String(repeating: "Line of lyrics for atom growth test\n", count: 80)

            let growTx = try writer.writeTracks(
                [grown],
                artworksByTrackID: [grown.id: [largeCover]],
                policy: .canWriteTags,
                operationName: "Grow Tags (\(url.lastPathComponent))"
            )
            // Confirm compact .sktagbak snapshot was used
            let backupPath = try XCTUnwrap(growTx.snapshots.first?.rawTagBackupPath)
            XCTAssertTrue(backupPath.hasSuffix(".sktagbak"), "Expected compact .sktagbak backup for \(url.lastPathComponent), got \(backupPath)")
            XCTAssertNotEqual(try MetadataIO.computeFileSHA256(at: url), preEditSHA256)

            // Rollback grown edit -> MUST match pre-edit SHA-256 byte-for-byte!
            _ = try writer.restoreTransaction(growTx, policy: .canWriteTags)
            XCTAssertEqual(
                try MetadataIO.computeFileSHA256(at: url),
                preEditSHA256,
                "Tag-growth rollback failed byte-identical SHA-256 for \(url.lastPathComponent)"
            )
            try TestAudioFixtures.assertValidWithFFprobe(url: url)

            // Phase B: Tag SHRINK (clearing existing metadata -> shrinks moov/RIFF/FORM)
            var shrunk = origTrack
            shrunk.title = ""
            shrunk.artists = []
            shrunk.album = ""
            shrunk.comment = nil

            let shrinkTx = try writer.writeTracks(
                [shrunk],
                artworksByTrackID: [shrunk.id: []],
                policy: .canWriteTags,
                operationName: "Shrink Tags (\(url.lastPathComponent))"
            )
            _ = try writer.restoreTransaction(shrinkTx, policy: .canWriteTags)
            XCTAssertEqual(
                try MetadataIO.computeFileSHA256(at: url),
                preEditSHA256,
                "Tag-shrink rollback failed byte-identical SHA-256 for \(url.lastPathComponent)"
            )
        }
    }

    // MARK: - 4(a) & 4(b). Magic-Byte Detection & Random Bytes Corruption Flagging

    func testMagicByteDetectionForMismatchedExtensionsAndRandomBytesCorruptFlagging() throws {
        // 4(a): Real FLAC renamed .mp3 MUST detect as .flac via magic bytes
        let wavURL = tempDir.appendingPathComponent("tone.wav")
        try TestAudioFixtures.writeSineWAV(to: wavURL, durationSeconds: 0.3)
        let flacURL = tempDir.appendingPathComponent("real.flac")
        try TestAudioFixtures.encodeWithFFmpeg(
            inputWAV: wavURL,
            outputURL: flacURL,
            extraArgs: ["-c:a", "flac", "-metadata", "title=Hidden FLAC"]
        )

        let disguisedMP3 = tempDir.appendingPathComponent("disguised.mp3")
        try FileManager.default.copyItem(at: flacURL, to: disguisedMP3)

        XCTAssertEqual(MetadataIO.detectMagicFormat(at: disguisedMP3), .flac)
        let (readDisguised, _) = try MetadataIO.readTrack(at: disguisedMP3)
        XCTAssertEqual(readDisguised.format, .flac)
        XCTAssertEqual(readDisguised.title, "Hidden FLAC")
        XCTAssertFalse(readDisguised.isCorrupt)
        XCTAssertFalse(MetadataIO.validateFileIntegrity(at: disguisedMP3).isCorrupt)

        // 4(b): Random bytes across ALL 7 extensions MUST be flagged corrupt by MetadataIO & LibraryHealthScanner
        let extensions = ["mp3", "flac", "m4a", "wav", "aiff", "dsf", "dff"]
        var tracksForHealth: [Track] = []
        for (idx, ext) in extensions.enumerated() {
            let randomURL = tempDir.appendingPathComponent("random_\(idx).\(ext)")
            // 64 KB random payload (large enough that naive MP3 sync scanners used to false-positive!)
            let garbage = deterministicRandomBytes(count: 65_536, seed: UInt64(idx + 1) * 0x1234_5678_9ABC_DEF0)
            try garbage.write(to: randomURL)

            XCTAssertNil(
                MetadataIO.detectMagicFormat(at: randomURL),
                "Random bytes with .\(ext) extension must not match any magic format"
            )
            let integrity = MetadataIO.validateFileIntegrity(at: randomURL)
            XCTAssertTrue(
                integrity.isCorrupt,
                "Random bytes with .\(ext) extension MUST be flagged corrupt by MetadataIO.validateFileIntegrity"
            )

            // Add unflagged Track record to verify LibraryHealthScanner detects it on disk!
            tracksForHealth.append(Track(
                filePath: randomURL.path,
                format: AudioFormat.from(fileExtension: ext),
                title: "Random \(ext)"
            ))
        }

        let report = LibraryHealthScanner.scan(
            tracks: tracksForHealth,
            options: HealthScanOptions(checkDiskIntegrity: true, checkFileExistence: true)
        )
        let corruptIssue = try XCTUnwrap(
            report.issues.first { $0.kind == .corruptOrTruncated },
            "LibraryHealthScanner must report corruptOrTruncated for all random-byte files"
        )
        XCTAssertEqual(
            Set(corruptIssue.trackIDs),
            Set(tracksForHealth.map(\.id)),
            "Every single random-byte file (.mp3, .flac, .m4a, .wav, .aiff, .dsf, .dff) must be flagged corrupt"
        )
    }

    // MARK: - 4(d). Truncated DSF Metadata Clamping & Flagging

    func testTruncatedDSFFlaggedCorruptAndClampsDurationToAvailableBytes() throws {
        let dsfURL = tempDir.appendingPathComponent("full.dsf")
        try TestAudioFixtures.writeSyntheticDSF(to: dsfURL)
        let fullData = try Data(contentsOf: dsfURL)

        let (fullTrack, _) = try MetadataIO.readTrack(at: dsfURL)
        XCTAssertFalse(fullTrack.isCorrupt)
        XCTAssertEqual(fullTrack.durationSeconds, 1.0, accuracy: 0.01)

        // Truncate DSF to keep header (92 bytes) + exactly 20 full stereo blocks (20 * 4096 * 2 = 163,840 bytes)
        let keptBlocks = 20
        let truncatedBytes = 92 + keptBlocks * 4096 * 2
        let truncURL = tempDir.appendingPathComponent("truncated.dsf")
        try Data(fullData.prefix(truncatedBytes)).write(to: truncURL)

        let (truncTrack, _) = try MetadataIO.readTrack(at: truncURL)
        XCTAssertTrue(truncTrack.isCorrupt, "Truncated DSF must be flagged isCorrupt == true")
        XCTAssertNotNil(truncTrack.corruptionReason)

        let expectedDuration = Double(keptBlocks * 4096 * 8) / 2_822_400.0
        XCTAssertEqual(
            truncTrack.durationSeconds,
            expectedDuration,
            accuracy: 0.001,
            "Truncated DSF duration must clamp to actual available bytes on disk (not header sampleCount)"
        )
        XCTAssertTrue(MetadataIO.validateFileIntegrity(at: truncURL).isCorrupt)
    }

    // MARK: - 4(e). CUE Sheet Out-of-Range & 0-Second Track Prevention

    func testCueSheetOutOfRangeTimesClampedAndZeroSecondTracksRejected() throws {
        let wavURL = tempDir.appendingPathComponent("short_album.wav")
        try TestAudioFixtures.writeSineWAV(to: wavURL, durationSeconds: 2.0)

        // Track 01 (0s..1s) valid, Track 02 (1s..5s -> clamped to 1s..2s), Track 03 (5s) & Track 04 (10s) out-of-range!
        let mixedCueText = """
        PERFORMER "Miles Davis"
        TITLE "Truncated Image"
        FILE "short_album.wav" WAVE
          TRACK 01 AUDIO
            TITLE "Valid First"
            INDEX 01 00:00:00
          TRACK 02 AUDIO
            TITLE "Clamped Second"
            INDEX 01 00:01:00
          TRACK 03 AUDIO
            TITLE "Out Of Range Third"
            INDEX 01 00:05:00
          TRACK 04 AUDIO
            TITLE "Out Of Range Fourth"
            INDEX 01 00:10:00
        """
        let mixedSheet = try CueSheetEngine.parse(text: mixedCueText, sheetPath: tempDir.appendingPathComponent("mixed.cue").path)
        let warnings = CueSheetEngine.validateTimestamps(mixedSheet, audioDurationsByFile: ["short_album.wav": 2.0])
        XCTAssertFalse(warnings.isEmpty, "validateTimestamps must flag out-of-range cue timestamps")

        let expanded = try CueSheetEngine.expandToVirtualTracks(mixedSheet, audioURL: wavURL)
        XCTAssertEqual(expanded.count, 2, "Out-of-range tracks past backing file duration must never emit 0-second tracks")
        XCTAssertTrue(expanded.allSatisfy { $0.durationSeconds > 0 }, "Zero-second tracks must NEVER be emitted")
        XCTAssertEqual(expanded[0].title, "Valid First")
        XCTAssertEqual(expanded[0].cueStartSeconds ?? -1, 0.0, accuracy: 0.01)
        XCTAssertEqual(expanded[0].cueEndSeconds ?? -1, 1.0, accuracy: 0.01)
        XCTAssertEqual(expanded[0].durationSeconds, 1.0, accuracy: 0.01)

        XCTAssertEqual(expanded[1].title, "Clamped Second")
        XCTAssertEqual(expanded[1].cueStartSeconds ?? -1, 1.0, accuracy: 0.01)
        XCTAssertEqual(expanded[1].cueEndSeconds ?? -1, 2.0, accuracy: 0.02)
        XCTAssertEqual(expanded[1].durationSeconds, 1.0, accuracy: 0.02)
        XCTAssertEqual(expanded[1].trackTotal, 2)

        // Duplicate INDEX 01 timestamps (would otherwise produce a 0-second Track 01)
        let dupCueText = """
        TITLE "Duplicate Index"
        FILE "short_album.wav" WAVE
          TRACK 01 AUDIO
            TITLE "Zero Length Dup"
            INDEX 01 00:00:00
          TRACK 02 AUDIO
            TITLE "Real Track"
            INDEX 01 00:00:00
        """
        let dupSheet = try CueSheetEngine.parse(text: dupCueText, sheetPath: tempDir.appendingPathComponent("dup.cue").path)
        let dupExpanded = try CueSheetEngine.expandToVirtualTracks(dupSheet, audioURL: wavURL)
        XCTAssertEqual(dupExpanded.count, 1)
        XCTAssertEqual(dupExpanded[0].title, "Real Track")
        XCTAssertEqual(dupExpanded[0].durationSeconds, 2.0, accuracy: 0.02)

        // ALL tracks out-of-range -> must throw instead of emitting broken 0-second tracks
        let allBadCueText = """
        TITLE "All Out Of Range"
        FILE "short_album.wav" WAVE
          TRACK 01 AUDIO
            TITLE "Way Past EOF"
            INDEX 01 05:00:00
        """
        let allBadSheet = try CueSheetEngine.parse(text: allBadCueText, sheetPath: tempDir.appendingPathComponent("bad.cue").path)
        XCTAssertThrowsError(try CueSheetEngine.expandToVirtualTracks(allBadSheet, audioURL: wavURL))
    }
}

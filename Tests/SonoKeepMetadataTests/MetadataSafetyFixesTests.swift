import XCTest
@testable import SonoKeepCore
@testable import SonoKeepMetadata

final class MetadataSafetyFixesTests: XCTestCase {

    private var tempDir: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        tempDir = try TestAudioFixtures.makeTempDirectory(prefix: "MetadataSafetyFixes")
    }

    override func tearDownWithError() throws {
        if let tempDir {
            try? FileManager.default.removeItem(at: tempDir)
        }
        try super.tearDownWithError()
    }

    // MARK: - P0-4: WAV Writer Audio Preservation

    func testWAVWritePreservesAudioWhenDataChunkTruncatedZeroOrMax() throws {
        let baseURL = tempDir.appendingPathComponent("valid.wav")
        try TestAudioFixtures.writeSineWAV(to: baseURL, durationSeconds: 0.2)
        let validBytes = try Data(contentsOf: baseURL)

        // Standard WAV from writeSineWAV has "data" at offset 36, size at 40..43, PCM payload at 44..
        XCTAssertEqual(String(decoding: validBytes[36..<40], as: UTF8.self), "data")
        let originalAudioPayload = Data(validBytes[44...])
        XCTAssertGreaterThan(originalAudioPayload.count, 1000)

        let taggedTrack = Track(filePath: baseURL.path, title: "Preserved Audio", artists: ["Audio Tester"])

        for badDeclaredSize: UInt32 in [0, 0xFFFF_FFFF, UInt32(originalAudioPayload.count + 8192)] {
            var malformed = validBytes
            malformed.replaceSubrange(40..<44, with: TestAudioFixtures.uint32LE(badDeclaredSize))

            let rewritten = try RIFFAndDSDCodec.writeWAV(originalData: malformed, track: taggedTrack, artworks: [])
            let outURL = tempDir.appendingPathComponent("fixed_\(badDeclaredSize).wav")
            try rewritten.write(to: outURL, options: .atomic)

            // Verify fixed data chunk has the exact original audio bytes
            XCTAssertEqual(String(decoding: rewritten[36..<40], as: UTF8.self), "data")
            let fixedSize = Int(rewritten[40])
                | (Int(rewritten[41]) << 8)
                | (Int(rewritten[42]) << 16)
                | (Int(rewritten[43]) << 24)
            XCTAssertEqual(fixedSize, originalAudioPayload.count)
            XCTAssertEqual(Data(rewritten[44..<(44 + fixedSize)]), originalAudioPayload)

            let (readBack, _) = try MetadataIO.readTrack(at: outURL)
            XCTAssertFalse(readBack.isCorrupt)
            XCTAssertEqual(readBack.title, "Preserved Audio")
            XCTAssertGreaterThan(readBack.durationSeconds, 0.15)
        }

        // WAV with NO data chunk at all MUST abort with corruptFile
        let noDataWAV = Data(validBytes[0..<36])
        XCTAssertThrowsError(try RIFFAndDSDCodec.writeWAV(originalData: noDataWAV, track: taggedTrack, artworks: [])) { err in
            guard case SonoKeepError.corruptFile = err else {
                XCTFail("Expected SonoKeepError.corruptFile, got \(err)")
                return
            }
        }
    }

    // MARK: - P0-5: ID3v2.3 Semicolon Titles & Single-Value Frames

    func testID3v23PreservesSemicolonsInSingleValueFramesWhileSplittingMultiValue() throws {
        // Build a synthetic ID3v2.3 tag with semicolons in single-value AND multi-value frames
        func v23TextFrame(_ id: String, _ text: String) -> Data {
            var payload = Data([0x01, 0xFF, 0xFE]) // UTF-16 with LE BOM
            payload.append(text.data(using: .utf16LittleEndian) ?? Data())
            var frame = Data(id.utf8)
            frame.append(TestAudioFixtures.uint32BE(UInt32(payload.count)))
            frame.append(Data([0x00, 0x00]))
            frame.append(payload)
            return frame
        }

        var body = Data()
        body.append(v23TextFrame("TIT2", "Act I; Scene II: Aria"))
        body.append(v23TextFrame("TALB", "Complete Works; Vol. 3"))
        body.append(v23TextFrame("TCOP", "1999 Label A; All Rights Reserved"))
        body.append(v23TextFrame("TPUB", "Edition Peters; Leipzig"))
        body.append(v23TextFrame("TSOT", "Act I; Scene II"))
        body.append(v23TextFrame("TPE1", "Artist One; Artist Two"))
        body.append(v23TextFrame("TPE2", "Album Artist A; Album Artist B"))
        body.append(v23TextFrame("TCOM", "Bach; Handel"))
        body.append(v23TextFrame("TCON", "Baroque; Classical"))
        body.append(v23TextFrame("TPE3", "Conductor One; Conductor Two"))

        var tag = Data("ID3".utf8)
        tag.append(contentsOf: [0x03, 0x00, 0x00]) // ID3v2.3
        let sz = UInt32(body.count)
        tag.append(contentsOf: [
            UInt8((sz >> 21) & 0x7F),
            UInt8((sz >> 14) & 0x7F),
            UInt8((sz >> 7) & 0x7F),
            UInt8(sz & 0x7F)
        ])
        tag.append(body)

        var track = Track(filePath: "/music/test.mp3")
        var artworks: [EmbeddedArtwork] = []
        try ID3TagCodec.parseID3v2(data: tag, into: &track, artworks: &artworks)

        // Single-value frames MUST keep semicolons intact
        XCTAssertEqual(track.title, "Act I; Scene II: Aria")
        XCTAssertEqual(track.album, "Complete Works; Vol. 3")
        XCTAssertEqual(track.copyright, "1999 Label A; All Rights Reserved")
        XCTAssertEqual(track.recordLabel, "Edition Peters; Leipzig")
        XCTAssertEqual(track.sortTitle, "Act I; Scene II")

        // Multi-value frames MUST still split on semicolons in ID3v2.3
        XCTAssertEqual(track.artists, ["Artist One", "Artist Two"])
        XCTAssertEqual(track.albumArtists, ["Album Artist A", "Album Artist B"])
        XCTAssertEqual(track.composers, ["Bach", "Handel"])
        XCTAssertEqual(track.genres, ["Baroque", "Classical"])
        XCTAssertEqual(track.conductors, ["Conductor One", "Conductor Two"])
    }

    // MARK: - P0-6: Unknown ID3 Frame Preservation & Zero-Size Frame Handling

    func testID3UnknownFramesRoundTripAndZeroSizeFrameContinues() throws {
        func makeV24Frame(_ id: String, payload: Data) -> Data {
            var f = Data(id.utf8)
            let sz = UInt32(payload.count)
            f.append(contentsOf: [
                UInt8((sz >> 21) & 0x7F),
                UInt8((sz >> 14) & 0x7F),
                UInt8((sz >> 7) & 0x7F),
                UInt8(sz & 0x7F)
            ])
            f.append(Data([0x00, 0x00]))
            f.append(payload)
            return f
        }

        // Minimal valid MPEG-1 Layer III frame (128 kbps, 44.1 kHz, 417 bytes)
        var fakeAudio = Data([0xFF, 0xFB, 0x90, 0x00])
        fakeAudio.append(Data(repeating: 0xAA, count: 413))

        var body = Data()
        // Zero-size frame right at the start MUST be skipped (continue), not break!
        body.append(makeV24Frame("TENC", payload: Data()))
        // Standard title after the zero-size frame
        var tit2 = Data([0x03])
        tit2.append(Data("After Zero Frame".utf8))
        body.append(makeV24Frame("TIT2", payload: tit2))

        // Unmodeled frames to preserve across write
        var privPayload = Data("com.example.serato".utf8)
        privPayload.append(0x00)
        privPayload.append(Data([0xDE, 0xAD, 0xBE, 0xEF]))
        body.append(makeV24Frame("PRIV", payload: privPayload))

        var ufidPayload = Data("http://musicbrainz.org".utf8)
        ufidPayload.append(0x00)
        ufidPayload.append(Data("12345678-1234-1234-1234-123456789abc".utf8))
        body.append(makeV24Frame("UFID", payload: ufidPayload))

        var wxxxPayload = Data([0x03])
        wxxxPayload.append(Data("Official".utf8))
        wxxxPayload.append(0x00)
        wxxxPayload.append(Data("https://example.org/album".utf8))
        body.append(makeV24Frame("WXXX", payload: wxxxPayload))

        var itunSmpb = Data([0x03])
        itunSmpb.append(Data("eng".utf8))
        itunSmpb.append(Data("iTunSMPB".utf8))
        itunSmpb.append(0x00)
        itunSmpb.append(Data(" 00000000 00000210 00000840 0000000000100000".utf8))
        body.append(makeV24Frame("COMM", payload: itunSmpb))

        var geobPayload = Data([0x00])
        geobPayload.append(Data("application/octet-stream\0file.bin\0Serato Markers2\0".utf8))
        geobPayload.append(Data([0x01, 0x02, 0x03, 0x04]))
        body.append(makeV24Frame("GEOB", payload: geobPayload))

        var origMP3 = Data("ID3".utf8)
        origMP3.append(contentsOf: [0x04, 0x00, 0x00])
        let bodySz = UInt32(body.count)
        origMP3.append(contentsOf: [
            UInt8((bodySz >> 21) & 0x7F),
            UInt8((bodySz >> 14) & 0x7F),
            UInt8((bodySz >> 7) & 0x7F),
            UInt8(bodySz & 0x7F)
        ])
        origMP3.append(body)
        origMP3.append(fakeAudio)

        let mp3URL = tempDir.appendingPathComponent("unknown_frames.mp3")
        try origMP3.write(to: mp3URL)

        // 1. Read verifies zero-size frame did not truncate parsing
        let (parsed, _) = try MetadataIO.readTrack(at: mp3URL)
        XCTAssertEqual(parsed.title, "After Zero Frame")

        // 2. Rewrite MP3 with an edited title
        var edited = parsed
        edited.title = "Edited Title"
        edited.comment = "User Comment"
        let rewritten = try ID3TagCodec.writeMP3(originalData: origMP3, track: edited, artworks: [], version: .v24)

        let rawFrames = ID3TagCodec.inspectMP3RawFrames(data: rewritten)
        let frameIDs = Set(rawFrames.map(\.frameID))
        XCTAssertTrue(frameIDs.contains("PRIV"), "PRIV frame must be preserved across MP3 writes")
        XCTAssertTrue(frameIDs.contains("UFID"), "UFID frame must be preserved across MP3 writes")
        XCTAssertTrue(frameIDs.contains("GEOB"), "GEOB frame must be preserved across MP3 writes")
        XCTAssertTrue(frameIDs.contains("WXXX:Official"), "WXXX frame must be preserved across MP3 writes")
        XCTAssertTrue(
            rawFrames.contains(where: { $0.frameID == "COMM" && $0.description.contains("iTunSMPB") }),
            "iTunSMPB COMM frame must be preserved across MP3 writes"
        )

        // Confirm edited title & comment still read back cleanly
        let mp3EditedURL = tempDir.appendingPathComponent("unknown_frames_edited.mp3")
        try rewritten.write(to: mp3EditedURL)
        let (reloaded, _) = try MetadataIO.readTrack(at: mp3EditedURL)
        XCTAssertEqual(reloaded.title, "Edited Title")
        XCTAssertEqual(reloaded.comment, "User Comment")
    }

    // MARK: - P0-11: DSF & DFF Overflow Rejection

    func testDSFAndDFFIntegerOverflowRejectedWithCorruptFile() {
        // Malformed DSF with UInt64.max in dsdChunkSize / totalFileSize / metadataPointer
        var badDSF = Data(repeating: 0, count: 128)
        badDSF.replaceSubrange(0..<4, with: Data("DSD ".utf8))
        badDSF.replaceSubrange(4..<12, with: TestAudioFixtures.uint64LE(UInt64.max))
        badDSF.replaceSubrange(12..<20, with: TestAudioFixtures.uint64LE(UInt64.max))
        badDSF.replaceSubrange(20..<28, with: TestAudioFixtures.uint64LE(UInt64.max))

        let dummyURL = tempDir.appendingPathComponent("malformed.dsf")
        XCTAssertThrowsError(try RIFFAndDSDCodec.readDSF(data: badDSF, url: dummyURL)) { err in
            guard case SonoKeepError.corruptFile = err else {
                XCTFail("Expected SonoKeepError.corruptFile, got \(err)")
                return
            }
        }
        XCTAssertThrowsError(try RIFFAndDSDCodec.writeDSF(originalData: badDSF, track: Track(filePath: dummyURL.path), artworks: [])) { err in
            guard case SonoKeepError.corruptFile = err else {
                XCTFail("Expected SonoKeepError.corruptFile, got \(err)")
                return
            }
        }

        // Malformed DSF with valid dsdChunkSize=28, valid fmt magic, but overflowing fmtChunkSize = Int.max
        var badDSFFmt = Data(repeating: 0, count: 128)
        badDSFFmt.replaceSubrange(0..<4, with: Data("DSD ".utf8))
        badDSFFmt.replaceSubrange(4..<12, with: TestAudioFixtures.uint64LE(28))
        badDSFFmt.replaceSubrange(12..<20, with: TestAudioFixtures.uint64LE(128))
        badDSFFmt.replaceSubrange(28..<32, with: Data("fmt ".utf8))
        badDSFFmt.replaceSubrange(32..<40, with: TestAudioFixtures.uint64LE(UInt64(Int.max)))
        XCTAssertThrowsError(try RIFFAndDSDCodec.readDSF(data: badDSFFmt, url: dummyURL))
        XCTAssertThrowsError(try RIFFAndDSDCodec.writeDSF(originalData: badDSFFmt, track: Track(filePath: dummyURL.path), artworks: []))

        // Malformed DFF with UInt64.max chunk size
        var badDFF = Data(repeating: 0, count: 64)
        badDFF.replaceSubrange(0..<4, with: Data("FRM8".utf8))
        badDFF.replaceSubrange(12..<16, with: Data("DSD ".utf8))
        badDFF.replaceSubrange(16..<20, with: Data("PROP".utf8))
        badDFF.replaceSubrange(20..<28, with: TestAudioFixtures.uint64BE(UInt64.max))
        let dummyDFF = tempDir.appendingPathComponent("malformed.dff")
        XCTAssertThrowsError(try RIFFAndDSDCodec.readDFF(data: badDFF, url: dummyDFF)) { err in
            guard case SonoKeepError.corruptFile = err else {
                XCTFail("Expected SonoKeepError.corruptFile, got \(err)")
                return
            }
        }
    }

    // MARK: - P0-8: Deterministic CUE UUIDs & Exact-Hash Dedup Safety

    func testDeterministicCueUUIDsAndExactHashDedupSafety() throws {
        let wavURL = tempDir.appendingPathComponent("album_image.wav")
        try TestAudioFixtures.writeSineWAV(to: wavURL, durationSeconds: 2.0)

        let cueURL = tempDir.appendingPathComponent("album_image.cue")
        let cueText = """
        PERFORMER "Miles Davis"
        TITLE "Kind of Blue"
        FILE "album_image.wav" WAVE
          TRACK 01 AUDIO
            TITLE "So What"
            INDEX 01 00:00:00
          TRACK 02 AUDIO
            TITLE "Freddie Freeloader"
            INDEX 01 00:01:00
        """
        try cueText.write(to: cueURL, atomically: true, encoding: .utf8)

        let sheet = try CueSheetEngine.parse(url: cueURL)
        let firstScan = try CueSheetEngine.expandToVirtualTracks(sheet, audioURL: wavURL)
        let secondScan = try CueSheetEngine.expandToVirtualTracks(sheet, audioURL: wavURL)

        XCTAssertEqual(firstScan.count, 2)
        XCTAssertEqual(firstScan.map(\.id), secondScan.map(\.id), "Rescanning the same CUE sheet must yield deterministic identical UUIDs")
        XCTAssertNotEqual(firstScan[0].id, firstScan[1].id)

        // Exact-hash duplicate finder MUST NOT flag tracks from the same CUE image as duplicates
        let sharedHash = try MetadataIO.computeFileSHA256(at: wavURL)
        let hashedTracks = firstScan.map { t -> Track in
            var copy = t
            copy.fileHash = sharedHash
            return copy
        }
        let groups = DuplicateFinder.findDuplicates(tracks: hashedTracks, method: .exactHash)
        XCTAssertTrue(groups.isEmpty, "Distinct CUE tracks sharing a parent image hash must not be flagged as exact-hash duplicates")
    }

    // MARK: - P0-10: FormatConverter Overwrite Protection

    func testFormatConverterRefusesToOverwriteSourceOrExistingBatchFiles() async throws {
        let wavURL = tempDir.appendingPathComponent("01 Song.wav")
        try TestAudioFixtures.writeSineWAV(to: wavURL, durationSeconds: 0.2)
        let origHash = try MetadataIO.computeFileSHA256(at: wavURL)

        let track = Track(filePath: wavURL.path, format: .wav, title: "Song", trackNumber: 1)
        let wavPreset = ConversionPreset(id: "wav", name: "WAV", targetFormat: .wav)

        // 1. Direct convert with outputURL == sourceURL MUST throw and leave source intact
        do {
            _ = try await FormatConverter.convert(track: track, outputURL: wavURL, preset: wavPreset)
            XCTFail("Expected FormatConverter.convert to throw when outputURL == sourceURL")
        } catch {
            // Expected
        }
        XCTAssertEqual(try MetadataIO.computeFileSHA256(at: wavURL), origHash)

        // 2. Batch convert into the SAME directory MUST resolve filename collision without overwriting source!
        let batchResults = try await FormatConverter.convertBatch(
            tracks: [track],
            outputDirectory: tempDir,
            preset: wavPreset,
            filenamePattern: "%track:02d% %title%"
        )
        XCTAssertEqual(batchResults.count, 1)
        XCTAssertNotEqual(
            URL(fileURLWithPath: batchResults[0].outputPath).standardizedFileURL.path,
            wavURL.standardizedFileURL.path
        )
        XCTAssertEqual(try MetadataIO.computeFileSHA256(at: wavURL), origHash, "Source file must remain untouched")
    }

    // MARK: - P0-1 & P0-2: Read-Only Policy & Undo Collision Safety

    func testFileOrganizerReadOnlyPolicyAndSafeTagWriterUndoNeverDeletesUnrelatedFile() throws {
        let srcURL = tempDir.appendingPathComponent("original.wav")
        let dstURL = tempDir.appendingPathComponent("moved/original.wav")
        try TestAudioFixtures.writeSineWAV(to: srcURL, durationSeconds: 0.15)
        let move = FileMoveRecord(trackID: UUID(), sourcePath: srcURL.path, destinationPath: dstURL.path)

        // P0-1: Read-only policy MUST block FileOrganizer.executeMoves & undoMoves
        XCTAssertThrowsError(try FileOrganizer.executeMoves([move], policy: .neverModifyFiles)) { err in
            guard case SonoKeepError.readOnlyPolicyViolation = err else {
                XCTFail("Expected readOnlyPolicyViolation, got \(err)")
                return
            }
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: srcURL.path))
        XCTAssertThrowsError(try FileOrganizer.undoMoves([move], policy: .neverModifyFiles)) { err in
            guard case SonoKeepError.readOnlyPolicyViolation = err else {
                XCTFail("Expected readOnlyPolicyViolation, got \(err)")
                return
            }
        }

        // P0-2: Execute move, place an UNRELATED file at srcURL, then undo via SafeTagWriter
        let writer = SafeTagWriter(snapshotDirectory: tempDir.appendingPathComponent("snaps"))
        var track = Track(filePath: srcURL.path, title: "Before Move", artists: ["Tester"])
        _ = try writer.writeTrack(track, policy: .canWriteTags, operationName: "Seed")

        track.title = "Edited Before Move"
        var tx = try writer.writeTracks([track], policy: .canWriteTags, operationName: "Edit + Move")
        tx.fileMoves = try FileOrganizer.executeMoves([move], policy: .canWriteTags)

        // Place unrelated file at the original path
        let unrelatedContent = Data("UNRELATED IMPORTANT DATA".utf8)
        try unrelatedContent.write(to: srcURL, options: .atomic)

        let restored = try writer.restoreTransaction(tx, policy: .canWriteTags)

        // Unrelated file at srcURL MUST be 100% intact!
        XCTAssertEqual(try Data(contentsOf: srcURL), unrelatedContent, "Undo must NEVER delete or overwrite an unrelated file at originalURL")
        // Original moved track must be restored to a non-colliding "(restored)" path
        let restoredPath = try XCTUnwrap(restored.first?.filePath)
        XCTAssertTrue(restoredPath.contains("(restored)"), "Expected non-colliding '(restored)' path, got \(restoredPath)")
        XCTAssertTrue(FileManager.default.fileExists(atPath: restoredPath))
        XCTAssertEqual(restored.first?.title, "Before Move")
    }

    // MARK: - P2: FLAC Vendor Preservation

    func testFLACVendorDefaultIsSonoKeep() {
        XCTAssertEqual(VorbisCommentCodec.defaultVendor, "SonoKeep 1.0")
    }

    // MARK: - Year edits must reach disk when the file already carries a DATE/TDRC/©day tag

    func testEditedYearIsWrittenWhenFileAlreadyHasReleaseDate() throws {
        let wav = tempDir.appendingPathComponent("year-src.wav")
        try TestAudioFixtures.writeSineWAV(to: wav, durationSeconds: 0.3)
        let variants: [(String, [String])] = [
            ("flac", ["-c:a", "flac", "-metadata", "date=2001"]),
            ("mp3", ["-c:a", "libmp3lame", "-id3v2_version", "3", "-metadata", "date=2001"]),
            ("mp3", ["-c:a", "libmp3lame", "-id3v2_version", "4", "-metadata", "date=2001-05-03"]),
            ("m4a", ["-c:a", "aac", "-metadata", "date=2001"]),
            ("wav", ["-c:a", "pcm_s16le", "-metadata", "date=2001"])
        ]
        let writer = SafeTagWriter(snapshotDirectory: tempDir.appendingPathComponent("snaps"), backupMode: .tagRegionOnly)
        for (index, (ext, args)) in variants.enumerated() {
            let url = tempDir.appendingPathComponent("year-\(index).\(ext)")
            try TestAudioFixtures.encodeWithFFmpeg(inputWAV: wav, outputURL: url, extraArgs: args)
            let (original, _) = try MetadataIO.readTrack(at: url)
            XCTAssertEqual(original.year, 2001, "fixture \(url.lastPathComponent) should start with year 2001")
            XCTAssertNotNil(original.releaseDate, "fixture \(url.lastPathComponent) should carry a release date")

            var edited = original
            edited.year = 1977   // what the table and Inspector Year editors change
            _ = try writer.writeTrack(edited, policy: .canWriteTags, operationName: "Edit Year")
            let (reread, _) = try MetadataIO.readTrack(at: url)
            XCTAssertEqual(reread.year, 1977, "Year edit was dropped on disk for \(url.lastPathComponent)")
            if original.releaseDate == "2001-05-03" {
                XCTAssertEqual(reread.releaseDate, "1977-05-03", "month/day suffix should be kept")
            }

            var cleared = reread
            cleared.year = nil
            _ = try writer.writeTrack(cleared, policy: .canWriteTags, operationName: "Clear Year")
            XCTAssertNil(try MetadataIO.readTrack(at: url).track.year, "Clearing Year must not leave the old date on disk for \(url.lastPathComponent)")
        }
    }

    func testExplicitReleaseDateEditStillWinsOverYear() {
        var previous = Track(filePath: "/tmp/x.flac")
        previous.year = 2001
        previous.releaseDate = "2001-05-03"
        var edited = previous
        edited.releaseDate = "1999-12-31"   // user edited Release Date, Year untouched
        XCTAssertEqual(SafeTagWriter.reconcilingReleaseDateWithEditedYear(edited, previous: previous).releaseDate, "1999-12-31")
        var both = previous
        both.year = 1980
        both.releaseDate = "1980-02-02"     // both edited together: keep exactly what the user typed
        XCTAssertEqual(SafeTagWriter.reconcilingReleaseDateWithEditedYear(both, previous: previous).releaseDate, "1980-02-02")
        XCTAssertEqual(SafeTagWriter.reconcilingReleaseDateWithEditedYear(previous, previous: previous), previous)
    }

    // MARK: - Audit #2: Case-Swap Intermediate Recovery & Never Swept

    func testTempSweeperNeverDeletesCaseSwapIntermediatesAndRecoversOrphanedSong() throws {
        let dir = tempDir.appendingPathComponent("case_swap_recovery", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        let uuid = UUID().uuidString
        // Verify none of the case-swap markers match isAtomicTempFileName
        XCTAssertFalse(SafeTagWriter.isAtomicTempFileName(".Song.flac.sk-undo-\(uuid).sktmp"))
        XCTAssertFalse(SafeTagWriter.isAtomicTempFileName(".Song.flac.sk-case-swap-\(uuid)"))
        XCTAssertFalse(SafeTagWriter.isAtomicTempFileName(".Song.flac.mb-case-\(uuid)"))
        XCTAssertFalse(SafeTagWriter.isAtomicTempFileName(".Song.flac.mb-undo-\(uuid)"))
        XCTAssertTrue(SafeTagWriter.isAtomicTempFileName(".Song.flac.sk-tmp-\(uuid).sktmp"))

        // Simulate a crash mid case-only rename leaving only the hidden intermediate on disk
        let orphaned = dir.appendingPathComponent(".My Track.wav.sk-case-swap-\(uuid)")
        try TestAudioFixtures.writeSineWAV(to: orphaned, durationSeconds: 0.2)
        let originalHash = try MetadataIO.computeFileSHA256(at: orphaned)

        // Also place a genuine leftover atomic temp file that SHOULD be swept
        let genuineTmp = dir.appendingPathComponent(".temp.wav.sk-tmp-\(uuid).sktmp")
        try Data("garbage".utf8).write(to: genuineTmp)

        let removed = SafeTagWriter.sweepLeftoverTempFiles(in: [dir], minimumAgeSeconds: 0)
        XCTAssertEqual(removed, 1, "Only genuine atomic temp files should be removed")
        XCTAssertFalse(FileManager.default.fileExists(atPath: genuineTmp.path))

        let recovered = dir.appendingPathComponent("My Track.wav")
        XCTAssertTrue(FileManager.default.fileExists(atPath: recovered.path), "Orphaned case-swap file must be recovered, never deleted")
        XCTAssertEqual(try MetadataIO.computeFileSHA256(at: recovered), originalHash)
    }

    // MARK: - Audit #3: Corrupt .sktagbak Must Throw and Leave Audio Untouched

    func testCorruptSktagbakSnapshotThrowsAndLeavesAudioUntouched() throws {
        let audioURL = tempDir.appendingPathComponent("precious.wav")
        try TestAudioFixtures.writeSineWAV(to: audioURL, durationSeconds: 0.3)
        let (origTrack, _) = try MetadataIO.readTrack(at: audioURL)

        let snapsDir = tempDir.appendingPathComponent("corrupt_snaps", isDirectory: true)
        let writer = SafeTagWriter(snapshotDirectory: snapsDir, backupMode: .tagRegionOnly)

        var edited = origTrack
        edited.title = "Updated Title"
        let tx = try writer.writeTracks([edited], policy: .canWriteTags, operationName: "Edit Title")
        let postEditHash = try MetadataIO.computeFileSHA256(at: audioURL)

        // Corrupt the .sktagbak file on disk (simulating bitrot or unknown newer schema)
        guard let backupPath = tx.snapshots.first?.rawTagBackupPath else {
            return XCTFail("Expected .sktagbak backup path")
        }
        try Data("SKTB\u{99}\u{99}corrupted_payload".utf8).write(to: URL(fileURLWithPath: backupPath))

        XCTAssertThrowsError(try writer.restoreTransaction(tx, policy: .canWriteTags))
        XCTAssertEqual(
            try MetadataIO.computeFileSHA256(at: audioURL),
            postEditHash,
            "Corrupt .sktagbak must NEVER overwrite the user's audio file!"
        )
    }

    // MARK: - Audit #8: WAL Replay Recovers Mid-Batch Snapshots

    func testBatchWriteWALMergesIntoLoadedTransactionOnCrashRecovery() throws {
        let snapsDir = tempDir.appendingPathComponent("wal_snaps", isDirectory: true)
        let writer = SafeTagWriter(snapshotDirectory: snapsDir, backupMode: .tagRegionOnly)
        let txID = UUID()
        let baseTx = TagEditTransaction(id: txID, operationName: "Large Batch", snapshots: [])
        try writer.persistTransactionManifest(baseTx)

        // Simulate 2 files appended to snapshots.wal.jsonl before a crash
        let snap1 = TagSnapshot(transactionID: txID, trackID: UUID(), filePath: "/tmp/a.wav", operationName: "Large Batch", previousTrack: Track(filePath: "/tmp/a.wav", title: "A"))
        let snap2 = TagSnapshot(transactionID: txID, trackID: UUID(), filePath: "/tmp/b.wav", operationName: "Large Batch", previousTrack: Track(filePath: "/tmp/b.wav", title: "B"))
        let walURL = writer.transactionWALURL(for: txID)
        let enc = JSONEncoder()
        var walData = try enc.encode(snap1)
        walData.append(0x0A)
        walData.append(try enc.encode(snap2))
        walData.append(0x0A)
        try walData.write(to: walURL)

        let recovered = writer.loadPersistedTransaction(id: txID)
        XCTAssertEqual(recovered?.snapshots.count, 2, "Crash recovery must merge WAL snapshots into transaction.json")
    }

    /// Foundation ends the app over a damaged byte in the name of a field, and these notes are read at every start.
    func testADamagedByteInTheNotesOfAnEditCostsOnlyItsLine() throws {
        let folder = tempDir.appendingPathComponent("snaps")
        let writer = SafeTagWriter(snapshotDirectory: folder)
        let songs = ["A", "B"].map { Track(filePath: "/Music/\($0).flac", title: $0) }
        let edit = TagEditTransaction(operationName: "Edit", snapshots: []), broken = TagEditTransaction(operationName: "Broken", snapshots: [])
        try writer.persistTransactionManifest(edit)
        try writer.persistTransactionManifest(broken)
        let damaged = Data("{\"snap".utf8) + Data([0xC9]) + Data("shot\":1}".utf8), newline = Data("\n".utf8)
        try damaged.write(to: writer.transactionManifestURL(for: broken.id))
        let lines = try songs.map { try JSONEncoder().encode(TagSnapshot(transactionID: edit.id, trackID: $0.id, filePath: $0.filePath, operationName: "Edit", previousTrack: $0)) }
        let journal = writer.transactionWALURL(for: edit.id)
        try (lines[0] + newline + damaged + newline + lines[1] + newline).write(to: journal)

        let loaded = writer.loadPersistedTransactions()
        XCTAssertEqual(loaded.map(\.id), [edit.id])
        XCTAssertEqual(loaded.first?.snapshots.map(\.previousTrack.title), ["A", "B"])
        XCTAssertNil(writer.loadPersistedTransaction(id: broken.id))
        XCTAssertEqual(try Data(contentsOf: writer.transactionManifestURL(for: broken.id)), damaged)
    }
}

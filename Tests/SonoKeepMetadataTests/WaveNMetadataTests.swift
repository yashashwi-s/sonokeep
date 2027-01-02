import CryptoKit
import Foundation
import XCTest
@testable import SonoKeepCore
@testable import SonoKeepMetadata

final class WaveNMetadataTests: XCTestCase {

    // MARK: - 1. TagWorkbench `[...]` Conditional Template Blocks

    func testConditionalTemplateBlocks() {
        var withYear = Track(
            filePath: "/Music/Kind of Blue/01 So What.flac",
            title: "So What",
            artists: ["Miles Davis"],
            album: "Kind of Blue",
            albumArtists: ["Miles Davis"],
            trackNumber: 1,
            discNumber: 2,
            year: 1959
        )

        // Default tag-formatting mode preserves literal brackets verbatim (backward compatibility)
        XCTAssertEqual(
            TagWorkbench.formatTemplate("%artist% [%year%]", for: withYear),
            "Miles Davis [1959]"
        )

        XCTAssertEqual(
            TagWorkbench.formatTemplate("[%year% - ]%album%", for: withYear, evaluateConditionalBlocks: true),
            "1959 - Kind of Blue"
        )
        XCTAssertEqual(
            TagWorkbench.formatTemplate("[%disc%-%track:02d% ]%title%", for: withYear, evaluateConditionalBlocks: true),
            "2-01 So What"
        )
        // Literal bracket block with no tokens is preserved verbatim
        XCTAssertEqual(
            TagWorkbench.formatTemplate("%title% [Live]", for: withYear, evaluateConditionalBlocks: true),
            "So What [Live]"
        )

        // Missing year omits entire bracketed prefix cleanly
        withYear.year = nil
        XCTAssertEqual(
            TagWorkbench.formatTemplate("[%year% - ]%album%", for: withYear, evaluateConditionalBlocks: true),
            "Kind of Blue"
        )

        // Multi-token block omitted if ANY token inside is empty
        withYear.discNumber = nil
        XCTAssertEqual(
            TagWorkbench.formatTemplate("[%disc%-%track:02d% ]%title%", for: withYear, evaluateConditionalBlocks: true),
            "So What"
        )

        // Nested conditional block
        withYear.year = 1959
        withYear.recordLabel = nil
        XCTAssertEqual(
            TagWorkbench.formatTemplate("[%year%[ (%label%)] - ]%album%", for: withYear, evaluateConditionalBlocks: true),
            "1959 - Kind of Blue"
        )
        withYear.recordLabel = "Columbia"
        XCTAssertEqual(
            TagWorkbench.formatTemplate("[%year%[ (%label%)] - ]%album%", for: withYear, evaluateConditionalBlocks: true),
            "1959 (Columbia) - Kind of Blue"
        )

        // FileOrganizer automatically evaluates conditional blocks in path templates
        var undated = withYear
        undated.id = UUID()
        undated.filePath = "/Incoming/undated.flac"
        undated.year = nil
        let plan = FileOrganizer.previewOrganizePlan(
            tracks: [withYear, undated],
            rootDirectory: URL(fileURLWithPath: "/Library"),
            pattern: "%albumartist%/[%year% - ]%album%/%track:02d% %title%"
        )
        XCTAssertEqual(plan.count, 2)
        XCTAssertTrue(plan[0].destinationPath.hasSuffix("/Miles Davis/1959 - Kind of Blue/01 So What.flac"))
        XCTAssertTrue(plan[1].destinationPath.hasSuffix("/Miles Davis/Kind of Blue/01 So What.flac"))
    }

    // MARK: - 2. FileOrganizer Album Sidecar Preservation

    func testFileOrganizerPreservesAlbumSidecarsSafely() throws {
        let root = try TestAudioFixtures.makeTempDirectory(prefix: "WaveNSidecars")
        defer { try? FileManager.default.removeItem(at: root) }
        let fm = FileManager.default

        let srcDir = root.appendingPathComponent("OldAlbum", isDirectory: true)
        let dstDir = root.appendingPathComponent("Organized/Miles Davis/1959 - Kind of Blue", isDirectory: true)
        try fm.createDirectory(at: srcDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: dstDir, withIntermediateDirectories: true)

        let track1Src = srcDir.appendingPathComponent("01 So What.flac")
        let track2Src = srcDir.appendingPathComponent("02 Freddie.flac")
        try Data("audio-1".utf8).write(to: track1Src)
        try Data("audio-2".utf8).write(to: track2Src)

        // Seed sibling album sidecars
        let coverSrc = srcDir.appendingPathComponent("cover.jpg")
        let bookletSrc = srcDir.appendingPathComponent("booklet.pdf")
        let cueSrc = srcDir.appendingPathComponent("album.cue")
        let logSrc = srcDir.appendingPathComponent("rip.log")
        let lrcSrc = srcDir.appendingPathComponent("01 So What.lrc")
        try Data("src-cover".utf8).write(to: coverSrc)
        try Data("src-booklet".utf8).write(to: bookletSrc)
        try Data("src-cue".utf8).write(to: cueSrc)
        try Data("src-log".utf8).write(to: logSrc)
        try Data("src-lrc".utf8).write(to: lrcSrc)

        // Pre-existing destination cover.jpg MUST NOT be overwritten
        let existingDstCover = dstDir.appendingPathComponent("cover.jpg")
        try Data("existing-dst-cover".utf8).write(to: existingDstCover)

        // Partial move (1 of 2 audio tracks leaves srcDir) -> sidecars stay in srcDir!
        let move1 = FileMoveRecord(
            trackID: UUID(),
            sourcePath: track1Src.path,
            destinationPath: dstDir.appendingPathComponent("01 So What.flac").path
        )
        _ = try FileOrganizer.executeMoves([move1], policy: .canWriteTags, preserveAlbumSidecars: true)
        XCTAssertTrue(fm.fileExists(atPath: bookletSrc.path), "Sidecars must stay while audio tracks remain in source folder")
        XCTAssertFalse(fm.fileExists(atPath: dstDir.appendingPathComponent("booklet.pdf").path))

        // Move the LAST audio track out of srcDir -> non-conflicting sidecars travel with it!
        let move2 = FileMoveRecord(
            trackID: UUID(),
            sourcePath: track2Src.path,
            destinationPath: dstDir.appendingPathComponent("02 Freddie.flac").path
        )
        _ = try FileOrganizer.executeMoves([move2], policy: .canWriteTags, preserveAlbumSidecars: true)

        XCTAssertTrue(fm.fileExists(atPath: dstDir.appendingPathComponent("booklet.pdf").path))
        XCTAssertTrue(fm.fileExists(atPath: dstDir.appendingPathComponent("album.cue").path))
        XCTAssertTrue(fm.fileExists(atPath: dstDir.appendingPathComponent("rip.log").path))
        XCTAssertTrue(fm.fileExists(atPath: dstDir.appendingPathComponent("01 So What.lrc").path))
        XCTAssertFalse(fm.fileExists(atPath: bookletSrc.path))

        // Existing destination cover.jpg was NOT overwritten, and source cover.jpg stayed safely behind
        XCTAssertEqual(try Data(contentsOf: existingDstCover), Data("existing-dst-cover".utf8))
        XCTAssertTrue(fm.fileExists(atPath: coverSrc.path))

        // Opt-out (`preserveAlbumSidecars: false`) leaves sidecars behind
        let srcDir2 = root.appendingPathComponent("NoSidecarMove", isDirectory: true)
        let dstDir2 = root.appendingPathComponent("NoSidecarDst", isDirectory: true)
        try fm.createDirectory(at: srcDir2, withIntermediateDirectories: true)
        let tOptOut = srcDir2.appendingPathComponent("track.flac")
        let artOptOut = srcDir2.appendingPathComponent("folder.png")
        try Data("audio".utf8).write(to: tOptOut)
        try Data("png".utf8).write(to: artOptOut)

        let optOutMove = FileMoveRecord(
            trackID: UUID(),
            sourcePath: tOptOut.path,
            destinationPath: dstDir2.appendingPathComponent("track.flac").path
        )
        _ = try FileOrganizer.executeMoves([optOutMove], policy: .canWriteTags, preserveAlbumSidecars: false)
        XCTAssertTrue(fm.fileExists(atPath: artOptOut.path))
        XCTAssertFalse(fm.fileExists(atPath: dstDir2.appendingPathComponent("folder.png").path))
    }

    // MARK: - 3. Bounded-Parallel FormatConverter.convertBatch

    func testFormatConverterBoundedParallelBatchPreservesDeterministicOrder() async throws {
        let dir = try TestAudioFixtures.makeTempDirectory(prefix: "WaveNParallelBatch")
        defer { try? FileManager.default.removeItem(at: dir) }

        let outDir = dir.appendingPathComponent("Converted", isDirectory: true)
        var sourceTracks: [Track] = []
        for i in 1...4 {
            let wavURL = dir.appendingPathComponent("source_\(i).wav")
            try TestAudioFixtures.writeSineWAV(
                to: wavURL,
                frequenciesHz: [220.0 * Double(i)],
                durationSeconds: 0.35
            )
            var t = Track(
                filePath: wavURL.path,
                format: .wav,
                codecName: "PCM",
                sampleRate: 44_100,
                bitDepth: 16,
                channels: 2,
                durationSeconds: 0.35,
                isLossless: true,
                title: "Movement \(i)",
                artists: ["Parallel Ensemble"],
                album: "Concurrency Suite",
                trackNumber: i
            )
            t.filePath = wavURL.path
            sourceTracks.append(t)
        }

        let preset = ConversionPreset(
            id: "alac-test",
            name: "ALAC Native",
            targetFormat: .alac,
            preserveTags: true,
            preserveArtwork: false
        )

        let results = try await FormatConverter.convertBatch(
            tracks: sourceTracks,
            outputDirectory: outDir,
            preset: preset,
            filenamePattern: "%track:02d% %title%",
            maxConcurrent: 2
        )

        XCTAssertEqual(results.count, 4)
        for (idx, result) in results.enumerated() {
            let expectedNumber = idx + 1
            XCTAssertEqual(result.sourcePath, sourceTracks[idx].filePath, "Result order must deterministically match input order")
            XCTAssertTrue(result.outputPath.hasSuffix(String(format: "%02d Movement %d.m4a", expectedNumber, expectedNumber)))
            XCTAssertTrue(FileManager.default.fileExists(atPath: result.outputPath))
            XCTAssertEqual(result.outputTrack.title, "Movement \(expectedNumber)")
            XCTAssertEqual(result.outputTrack.format, .alac)
        }
    }

    // MARK: - 4. Safe Raw-Frame Round-Trip for MP4, Ogg/Opus, and APEv2

    func testMP4SafeRawFrameRoundTripPreservesArtworkAndMdatAndRollsBack() async throws {
        let dir = try TestAudioFixtures.makeTempDirectory(prefix: "WaveNRawMP4")
        defer { try? FileManager.default.removeItem(at: dir) }

        // Encode a real native CoreAudio ALAC .m4a with embedded JPEG artwork + freeform custom field
        let wavURL = dir.appendingPathComponent("seed.wav")
        try TestAudioFixtures.writeSineWAV(to: wavURL, durationSeconds: 0.3)
        let m4aURL = dir.appendingPathComponent("master.m4a")
        let coverJPEG = try TestAudioFixtures.makeTestImage(width: 64, height: 64, format: .jpeg)
        let artwork = EmbeddedArtwork(kind: .frontCover, mimeType: "image/jpeg", width: 64, height: 64, data: coverJPEG)

        var seedTrack = Track(
            filePath: wavURL.path,
            format: .wav,
            title: "Original MP4 Title",
            artists: ["Miles Davis"],
            album: "Kind of Blue",
            year: 1959,
            customFields: ["EDITION": ["1959 Mono"]]
        )
        let conv = try await FormatConverter.convert(
            track: seedTrack,
            outputURL: m4aURL,
            preset: ConversionPreset(id: "alac", name: "ALAC", targetFormat: .alac, preserveTags: true, preserveArtwork: true),
            artworksOverride: [artwork]
        )
        seedTrack = conv.outputTrack

        let preBytes = try Data(contentsOf: m4aURL)
        let preReport = RawTagInspectorCodec.inspect(url: m4aURL, policy: .canWriteTags)
        XCTAssertEqual(preReport.containerKind, .mp4)
        XCTAssertTrue(preReport.canEditInSafeMode)

        let titleFrame = try XCTUnwrap(preReport.frames.first { $0.frameIdentifier == "©nam" })
        XCTAssertTrue(titleFrame.isEditable)
        let coverFrame = try XCTUnwrap(preReport.frames.first { $0.frameIdentifier == "covr" })
        XCTAssertTrue(coverFrame.isBinaryOpaque)
        XCTAssertFalse(coverFrame.isEditable)
        let preCoverSHA = try XCTUnwrap(coverFrame.binarySHA256)

        let writer = SafeTagWriter(snapshotDirectory: dir.appendingPathComponent("Snapshots"), backupMode: .tagRegionOnly)
        let changes: [RawTagStagedChange] = [
            RawTagStagedChange(kind: .modify, frameIdentifier: "©nam", occurrenceIndex: 1, beforeValue: titleFrame.rawValue, afterValue: "Updated MP4 Title"),
            RawTagStagedChange(kind: .add, frameIdentifier: "----", descriptionKey: "com.apple.iTunes:MASTERING", afterValue: "Analog Tape")
        ]

        let writeResult = try RawTagInspectorCodec.applySafeChanges(
            to: seedTrack,
            changes: changes,
            safeTagWriter: writer,
            policy: .canWriteTags
        )
        XCTAssertEqual(writeResult.reloadedTrack.title, "Updated MP4 Title")
        XCTAssertEqual(writeResult.reloadedTrack.customFields["MASTERING"], ["Analog Tape"])
        let postCover = try XCTUnwrap(writeResult.updatedReport.frames.first { $0.frameIdentifier == "covr" })
        XCTAssertEqual(postCover.binarySHA256, preCoverSHA, "Binary covr atom must remain byte-for-byte identical")

        // Rollback restores original file bytes cleanly
        let restored = try writer.restoreTransactionCollectingErrors(writeResult.transaction, policy: .canWriteTags)
        XCTAssertTrue(restored.errors.isEmpty)
        XCTAssertEqual(try Data(contentsOf: m4aURL), preBytes)
    }

    func testOggOpusSafeRawFrameRoundTripAndRollback() throws {
        let dir = try TestAudioFixtures.makeTempDirectory(prefix: "WaveNRawOgg")
        defer { try? FileManager.default.removeItem(at: dir) }

        let opusURL = dir.appendingPathComponent("test.opus")
        try makeSyntheticOpusFile(at: opusURL)
        let preBytes = try Data(contentsOf: opusURL)

        let (track, _) = try MetadataIO.readTrack(at: opusURL)
        let preReport = RawTagInspectorCodec.inspect(url: opusURL, policy: .canWriteTags)
        XCTAssertEqual(preReport.containerKind, .vorbisOgg)
        XCTAssertTrue(preReport.canEditInSafeMode)

        let titleFrame = try XCTUnwrap(preReport.frames.first { $0.frameIdentifier.uppercased() == "TITLE" })
        let picFrame = try XCTUnwrap(preReport.frames.first { $0.frameIdentifier.uppercased() == "METADATA_BLOCK_PICTURE" })
        XCTAssertTrue(picFrame.isBinaryOpaque)
        XCTAssertFalse(picFrame.isEditable)
        let prePicSHA = try XCTUnwrap(picFrame.binarySHA256)

        let writer = SafeTagWriter(snapshotDirectory: dir.appendingPathComponent("Snapshots"), backupMode: .tagRegionOnly)
        let changes: [RawTagStagedChange] = [
            RawTagStagedChange(kind: .modify, frameIdentifier: "TITLE", occurrenceIndex: 1, beforeValue: titleFrame.rawValue, afterValue: "Opus Edited"),
            RawTagStagedChange(kind: .add, frameIdentifier: "CATALOGNUMBER", afterValue: "ECM 1064")
        ]

        let writeResult = try RawTagInspectorCodec.applySafeChanges(
            to: track,
            changes: changes,
            safeTagWriter: writer,
            policy: .canWriteTags
        )
        XCTAssertEqual(writeResult.reloadedTrack.title, "Opus Edited")
        XCTAssertEqual(writeResult.reloadedTrack.catalogNumber, "ECM 1064")
        let postPic = try XCTUnwrap(writeResult.updatedReport.frames.first { $0.frameIdentifier.uppercased() == "METADATA_BLOCK_PICTURE" })
        XCTAssertEqual(postPic.binarySHA256, prePicSHA, "Opaque Ogg picture block must stay verbatim")

        let restored = try writer.restoreTransactionCollectingErrors(writeResult.transaction, policy: .canWriteTags)
        XCTAssertTrue(restored.errors.isEmpty)
        XCTAssertEqual(try Data(contentsOf: opusURL), preBytes)
    }

    func testAPEv2SafeRawFrameRoundTripPreservesBinaryCoverAndRollsBack() throws {
        let dir = try TestAudioFixtures.makeTempDirectory(prefix: "WaveNRawAPE")
        defer { try? FileManager.default.removeItem(at: dir) }

        let apeURL = dir.appendingPathComponent("sample.ape")
        try TestAudioFixtures.writeSyntheticAPE(to: apeURL)
        let baseAudio = try Data(contentsOf: apeURL)
        let coverJPEG = try TestAudioFixtures.makeTestImage(width: 32, height: 32, format: .jpeg)
        let artwork = EmbeddedArtwork(kind: .frontCover, mimeType: "image/jpeg", width: 32, height: 32, data: coverJPEG)
        let seedTrack = Track(
            filePath: apeURL.path,
            format: .ape,
            title: "APE Original",
            artists: ["Bill Evans"],
            album: "Waltz for Debby"
        )
        let taggedData = APEv2Codec.writeAPEv2(originalData: baseAudio, track: seedTrack, artworks: [artwork])
        try taggedData.write(to: apeURL, options: .atomic)

        let preBytes = try Data(contentsOf: apeURL)
        let (track, _) = try MetadataIO.readTrack(at: apeURL)
        let preReport = RawTagInspectorCodec.inspect(url: apeURL, policy: .canWriteTags)
        XCTAssertEqual(preReport.containerKind, .apev2)
        XCTAssertTrue(preReport.canEditInSafeMode)

        let titleFrame = try XCTUnwrap(preReport.frames.first { $0.frameIdentifier.uppercased() == "TITLE" })
        let coverFrame = try XCTUnwrap(preReport.frames.first { $0.frameIdentifier.uppercased().hasPrefix("COVER ART") })
        XCTAssertTrue(coverFrame.isBinaryOpaque)
        XCTAssertFalse(coverFrame.isEditable)
        let preCoverSHA = try XCTUnwrap(coverFrame.binarySHA256)

        let writer = SafeTagWriter(snapshotDirectory: dir.appendingPathComponent("Snapshots"), backupMode: .tagRegionOnly)
        let changes: [RawTagStagedChange] = [
            RawTagStagedChange(kind: .modify, frameIdentifier: "Title", occurrenceIndex: 1, beforeValue: titleFrame.rawValue, afterValue: "APE Updated"),
            RawTagStagedChange(kind: .add, frameIdentifier: "Catalog", afterValue: "RLP 399")
        ]

        let writeResult = try RawTagInspectorCodec.applySafeChanges(
            to: track,
            changes: changes,
            safeTagWriter: writer,
            policy: .canWriteTags
        )
        XCTAssertEqual(writeResult.reloadedTrack.title, "APE Updated")
        XCTAssertEqual(writeResult.reloadedTrack.catalogNumber, "RLP 399")
        let postCover = try XCTUnwrap(writeResult.updatedReport.frames.first { $0.frameIdentifier.uppercased().hasPrefix("COVER ART") })
        XCTAssertEqual(postCover.binarySHA256, preCoverSHA, "Binary APEv2 cover item must remain byte-for-byte identical")

        let restored = try writer.restoreTransactionCollectingErrors(writeResult.transaction, policy: .canWriteTags)
        XCTAssertTrue(restored.errors.isEmpty)
        XCTAssertEqual(try Data(contentsOf: apeURL), preBytes)
    }

    // MARK: - 5. FileOrganizer Sidecar Undo Journal, Preview & Ambiguous Split Skip (H6)

    func testFileOrganizerSidecarUndoJournalPreviewAndAmbiguousSplitSkip() throws {
        let root = try TestAudioFixtures.makeTempDirectory(prefix: "WaveNSidecarUndoSplit")
        defer { try? FileManager.default.removeItem(at: root) }
        let fm = FileManager.default

        // 1) Unambiguous single-destination move: previewSidecarMoves matches executed sidecars & undoMoves restores BOTH!
        let srcDir = root.appendingPathComponent("AlbumSrc", isDirectory: true)
        let dstDir = root.appendingPathComponent("AlbumDst", isDirectory: true)
        try fm.createDirectory(at: srcDir, withIntermediateDirectories: true)

        let t1Src = srcDir.appendingPathComponent("01 Track.flac")
        let t2Src = srcDir.appendingPathComponent("02 Track.flac")
        let coverSrc = srcDir.appendingPathComponent("cover.jpg")
        let bookletSrc = srcDir.appendingPathComponent("booklet.pdf")
        try Data("audio-1".utf8).write(to: t1Src)
        try Data("audio-2".utf8).write(to: t2Src)
        try Data("cover-bytes".utf8).write(to: coverSrc)
        try Data("pdf-bytes".utf8).write(to: bookletSrc)

        let plan: [OrganizePlanItem] = [
            OrganizePlanItem(trackID: UUID(), sourcePath: t1Src.path, destinationPath: dstDir.appendingPathComponent("01 Track.flac").path, willChange: true, collisionResolved: false),
            OrganizePlanItem(trackID: UUID(), sourcePath: t2Src.path, destinationPath: dstDir.appendingPathComponent("02 Track.flac").path, willChange: true, collisionResolved: false)
        ]

        let previewedSidecars = FileOrganizer.previewSidecarMoves(for: plan)
        XCTAssertEqual(
            Set(previewedSidecars.map { URL(fileURLWithPath: $0.sourcePath).lastPathComponent }),
            Set(["cover.jpg", "booklet.pdf"])
        )

        let executed = try FileOrganizer.executeMoves(plan.map(\.moveRecord), policy: .canWriteTags, preserveAlbumSidecars: true)
        XCTAssertEqual(executed.count, 4, "Returned records must include both audio moves and both moved sidecars")
        XCTAssertTrue(fm.fileExists(atPath: dstDir.appendingPathComponent("cover.jpg").path))
        XCTAssertTrue(fm.fileExists(atPath: dstDir.appendingPathComponent("booklet.pdf").path))
        XCTAssertFalse(fm.fileExists(atPath: coverSrc.path))
        XCTAssertFalse(fm.fileExists(atPath: bookletSrc.path))

        // Undo journal cleanly restores BOTH audio tracks AND sidecars
        _ = try FileOrganizer.undoMoves(executed, policy: .canWriteTags)
        XCTAssertTrue(fm.fileExists(atPath: t1Src.path))
        XCTAssertTrue(fm.fileExists(atPath: t2Src.path))
        XCTAssertTrue(fm.fileExists(atPath: coverSrc.path))
        XCTAssertTrue(fm.fileExists(atPath: bookletSrc.path))
        XCTAssertFalse(fm.fileExists(atPath: dstDir.appendingPathComponent("cover.jpg").path))
        XCTAssertFalse(fm.fileExists(atPath: dstDir.appendingPathComponent("booklet.pdf").path))

        // 2) Ambiguous multi-destination split: tracks from srcDir go to 2 different destinations -> sidecars MUST stay!
        let splitDstA = root.appendingPathComponent("SplitA", isDirectory: true)
        let splitDstB = root.appendingPathComponent("SplitB", isDirectory: true)
        let splitPlan: [OrganizePlanItem] = [
            OrganizePlanItem(trackID: UUID(), sourcePath: t1Src.path, destinationPath: splitDstA.appendingPathComponent("01 Track.flac").path, willChange: true, collisionResolved: false),
            OrganizePlanItem(trackID: UUID(), sourcePath: t2Src.path, destinationPath: splitDstB.appendingPathComponent("02 Track.flac").path, willChange: true, collisionResolved: false)
        ]
        XCTAssertTrue(FileOrganizer.previewSidecarMoves(for: splitPlan).isEmpty, "Split destinations must not preview shared folder sidecar moves")

        let executedSplit = try FileOrganizer.executeMoves(splitPlan.map(\.moveRecord), policy: .canWriteTags, preserveAlbumSidecars: true)
        XCTAssertEqual(executedSplit.count, 2, "Only audio moves should execute when source directory splits across 2+ destinations")
        XCTAssertTrue(fm.fileExists(atPath: coverSrc.path), "Shared cover.jpg must remain in source folder on ambiguous split")
        XCTAssertTrue(fm.fileExists(atPath: bookletSrc.path), "Shared booklet.pdf must remain in source folder on ambiguous split")
        XCTAssertFalse(fm.fileExists(atPath: splitDstA.appendingPathComponent("cover.jpg").path))
        XCTAssertFalse(fm.fileExists(atPath: splitDstB.appendingPathComponent("cover.jpg").path))
    }

    // MARK: - 6. OggOpusCodec Complete-Consumption Strictness (M13) & MP4TagCodec Extended-Size + STCO Bounds (H11)

    func testOggOpusCodecRejectsTrailingGarbageAndTruncatedPages() throws {
        let dir = try TestAudioFixtures.makeTempDirectory(prefix: "WaveNOggStrict")
        defer { try? FileManager.default.removeItem(at: dir) }

        let opusURL = dir.appendingPathComponent("clean.opus")
        try makeSyntheticOpusFile(at: opusURL)
        let validData = try Data(contentsOf: opusURL)

        let pages = try OggOpusCodec.parsePages(from: validData)
        XCTAssertEqual(pages.count, 3)

        // Trailing garbage shorter than 27-byte header must throw (never silently dropped)
        var shortTrailing = validData
        shortTrailing.append(Data("GARBAGE123".utf8))
        XCTAssertThrowsError(try OggOpusCodec.parsePages(from: shortTrailing))

        // Trailing non-OggS garbage >= 27 bytes must throw (never silently keeping parsed prefix)
        var longTrailing = validData
        longTrailing.append(Data(repeating: 0xAA, count: 40))
        XCTAssertThrowsError(try OggOpusCodec.parsePages(from: longTrailing))

        // Truncated final page must throw
        let truncated = Data(validData.dropLast(3))
        XCTAssertThrowsError(try OggOpusCodec.parsePages(from: truncated))
    }

    func testMP4TagCodecPreservesExtendedSizeHeadersAndValidatesSTCOBounds() throws {
        func buildMinimalMP4(useExtendedTrakAndStbl: Bool, stcoOffsetOverride: UInt32?) -> (data: Data, mdatPayloadOffset: Int, mdatPayload: Data) {
            let ftyp = MP4TagCodec.buildBox(type: "ftyp", payload: Data("M4A \0\0\0\0M4A mp42isom".utf8))
            let mdatPayload = Data("AUDIO-CHUNK-PAYLOAD-0123456789ABCDEF".utf8)
            let mdat = MP4TagCodec.buildBox(type: "mdat", payload: mdatPayload)

            func makeMoov(chunkOffset: UInt32) -> Data {
                var stcoPayload = Data([0, 0, 0, 0]) // version/flags
                stcoPayload.append(BinaryEncode.uint32BE(1)) // entryCount = 1
                stcoPayload.append(BinaryEncode.uint32BE(chunkOffset))
                let stco = MP4TagCodec.buildBox(type: "stco", payload: stcoPayload)
                let stbl = MP4TagCodec.buildBox(type: "stbl", payload: stco, useExtendedHeader: useExtendedTrakAndStbl)
                let minf = MP4TagCodec.buildBox(type: "minf", payload: stbl)
                let mdia = MP4TagCodec.buildBox(type: "mdia", payload: minf)
                let trak = MP4TagCodec.buildBox(type: "trak", payload: mdia, useExtendedHeader: useExtendedTrakAndStbl)
                return MP4TagCodec.buildBox(type: "moov", payload: trak)
            }

            // Two-pass offset computation so faststart moov precedes mdat with exact stco pointing to mdat payloadStart
            let probeMoov = makeMoov(chunkOffset: 0)
            let exactMdatPayloadOffset = ftyp.count + probeMoov.count + 8
            let chosenOffset = stcoOffsetOverride ?? UInt32(exactMdatPayloadOffset)
            let moov = makeMoov(chunkOffset: chosenOffset)

            var file = Data()
            file.append(ftyp)
            file.append(moov)
            file.append(mdat)
            return (file, exactMdatPayloadOffset, mdatPayload)
        }

        // 1) Extended-size (size == 1, 16-byte header) trak & stbl MUST preserve exact 16-byte headers and shift stco cleanly!
        let extFixture = buildMinimalMP4(useExtendedTrakAndStbl: true, stcoOffsetOverride: nil)
        let track = Track(
            filePath: "/tmp/ext.m4a",
            format: .alac,
            title: "Extended Header Preservation Verification " + String(repeating: "X", count: 120),
            artists: ["Miles Davis"],
            album: "Kind of Blue"
        )
        let rewritten = try MP4TagCodec.writeMP4(originalData: extFixture.data, track: track, artworks: [])

        let topAtoms = try MP4TagCodec.parseChildAtomsStrict(in: rewritten, range: 0..<rewritten.count)
        let newMoov = try XCTUnwrap(topAtoms.first(where: { $0.type == "moov" }))
        let newMdat = try XCTUnwrap(topAtoms.first(where: { $0.type == "mdat" }))
        XCTAssertEqual(Data(rewritten[newMdat.payloadStart..<newMdat.end]), extFixture.mdatPayload)

        let moovChildren = try MP4TagCodec.parseChildAtomsStrict(in: rewritten, range: newMoov.payloadStart..<newMoov.end)
        let newTrak = try XCTUnwrap(moovChildren.first(where: { $0.type == "trak" }))
        XCTAssertEqual(newTrak.headerSize, 16, "64-bit extended trak header MUST be preserved verbatim")
        let trakChildren = try MP4TagCodec.parseChildAtomsStrict(in: rewritten, range: newTrak.payloadStart..<newTrak.end)
        let newMdia = try XCTUnwrap(trakChildren.first(where: { $0.type == "mdia" }))
        let mdiaChildren = try MP4TagCodec.parseChildAtomsStrict(in: rewritten, range: newMdia.payloadStart..<newMdia.end)
        let newMinf = try XCTUnwrap(mdiaChildren.first(where: { $0.type == "minf" }))
        let minfChildren = try MP4TagCodec.parseChildAtomsStrict(in: rewritten, range: newMinf.payloadStart..<newMinf.end)
        let newStbl = try XCTUnwrap(minfChildren.first(where: { $0.type == "stbl" }))
        XCTAssertEqual(newStbl.headerSize, 16, "64-bit extended stbl header MUST be preserved verbatim")
        let stblChildren = try MP4TagCodec.parseChildAtomsStrict(in: rewritten, range: newStbl.payloadStart..<newStbl.end)
        let newStco = try XCTUnwrap(stblChildren.first(where: { $0.type == "stco" }))
        let offPos = newStco.payloadStart + 8
        let newChunkOffset = (UInt32(rewritten[offPos]) << 24)
            | (UInt32(rewritten[offPos + 1]) << 16)
            | (UInt32(rewritten[offPos + 2]) << 8)
            | UInt32(rewritten[offPos + 3])
        XCTAssertEqual(Int(newChunkOffset), newMdat.payloadStart, "Shifted stco offset must match exact rebuilt mdat payload start")

        // 2) Out-of-bounds stco offset (before mdatDataStart or past EOF) MUST be rejected before writing
        let oobHighFixture = buildMinimalMP4(useExtendedTrakAndStbl: false, stcoOffsetOverride: 999_999)
        XCTAssertThrowsError(try MP4TagCodec.writeMP4(originalData: oobHighFixture.data, track: track, artworks: []))

        let oobLowFixture = buildMinimalMP4(useExtendedTrakAndStbl: false, stcoOffsetOverride: 4)
        XCTAssertThrowsError(try MP4TagCodec.writeMP4(originalData: oobLowFixture.data, track: track, artworks: []))
    }

    // MARK: - Synthetic Ogg Opus Builder

    private func makeSyntheticOpusFile(at url: URL) throws {
        func uint32LE(_ v: UInt32) -> Data {
            Data([UInt8(v & 0xFF), UInt8((v >> 8) & 0xFF), UInt8((v >> 16) & 0xFF), UInt8((v >> 24) & 0xFF)])
        }
        func uint16LE(_ v: UInt16) -> Data {
            Data([UInt8(v & 0xFF), UInt8((v >> 8) & 0xFF)])
        }

        let serial: UInt32 = 0x1122_3344

        // Page 0: OpusHead BOS packet (19 bytes)
        var opusHead = Data("OpusHead".utf8)
        opusHead.append(1)                       // version
        opusHead.append(2)                       // channels
        opusHead.append(uint16LE(312))           // pre-skip
        opusHead.append(uint32LE(48_000))        // input sample rate
        opusHead.append(uint16LE(0))             // output gain
        opusHead.append(0)                       // mapping family
        let page0 = OggOpusCodec.OggPage(
            version: 0,
            headerType: 0x02, // BOS
            granulePosition: 0,
            serialNumber: serial,
            sequenceNumber: 0,
            checksum: 0,
            segmentTable: [UInt8(opusHead.count)],
            payload: opusHead
        )

        // Page 1: OpusTags comment packet with TITLE + opaque METADATA_BLOCK_PICTURE
        var vc = Data()
        let vendor = Data("libopus 1.4".utf8)
        vc.append(uint32LE(UInt32(vendor.count)))
        vc.append(vendor)
        let fakePicBase64 = Data([0x00, 0x00, 0x00, 0x03, 0xDE, 0xAD, 0xBE, 0xEF]).base64EncodedString()
        let comments = [
            "TITLE=Opus Original",
            "ARTIST=Keith Jarrett",
            "METADATA_BLOCK_PICTURE=\(fakePicBase64)"
        ]
        vc.append(uint32LE(UInt32(comments.count)))
        for c in comments {
            let bytes = Data(c.utf8)
            vc.append(uint32LE(UInt32(bytes.count)))
            vc.append(bytes)
        }
        var opusTags = Data("OpusTags".utf8)
        opusTags.append(vc)
        let page1 = OggOpusCodec.OggPage(
            version: 0,
            headerType: 0x00,
            granulePosition: 0,
            serialNumber: serial,
            sequenceNumber: 1,
            checksum: 0,
            segmentTable: [UInt8(opusTags.count)],
            payload: opusTags
        )

        // Page 2: Synthetic Opus audio page (EOS, granule = 48000 samples = 1.0s)
        let audioPayload = Data([0xF8, 0xFF, 0xFE, 0x11, 0x22, 0x33, 0x44, 0x55])
        let page2 = OggOpusCodec.OggPage(
            version: 0,
            headerType: 0x04, // EOS
            granulePosition: 48_312,
            serialNumber: serial,
            sequenceNumber: 2,
            checksum: 0,
            segmentTable: [UInt8(audioPayload.count)],
            payload: audioPayload
        )

        var file = Data()
        file.append(page0.serializeWithValidCRC())
        file.append(page1.serializeWithValidCRC())
        file.append(page2.serializeWithValidCRC())
        try file.write(to: url, options: .atomic)
    }

    // MARK: - 7. Wave N Release Hardening Regressions (MP4, Ogg/Opus, FileOrganizer)

    func testMP4NestedSizeToEOFRejectionFreeBeforeHdlrClampingAndNonZeroSliceStartIndex() throws {
        func makeBox(type: String, payload: Data) -> Data {
            var out = Data()
            var sizeBE = UInt32(8 + payload.count).bigEndian
            withUnsafeBytes(of: &sizeBE) { out.append(contentsOf: $0) }
            out.append(type.data(using: .isoLatin1)!)
            out.append(payload)
            return out
        }

        func makeMP4WithCustomMoov(
            metaPrefixFree: Bool,
            nestedSizeZeroInsideMoov: Bool
        ) -> Data {
            let ftyp = makeBox(type: "ftyp", payload: Data("M4A \u{00}\u{00}\u{00}\u{00}M4A isom".utf8))
            var mvhdPayload = Data(repeating: 0, count: 20)
            // timescale = 1000, duration = 5000
            mvhdPayload[14] = 0x03; mvhdPayload[15] = 0xE8
            mvhdPayload[18] = 0x13; mvhdPayload[19] = 0x88
            let mvhd = makeBox(type: "mvhd", payload: mvhdPayload)

            // Build udta -> meta (FullBox 4 zeros + optional `free` before `hdlr` + `ilst`)
            var hdlrPayload = Data(repeating: 0, count: 8)
            hdlrPayload.append(Data("mdirappl".utf8))
            hdlrPayload.append(Data(repeating: 0, count: 9))
            let hdlr = makeBox(type: "hdlr", payload: hdlrPayload)

            let titleData = MP4TagCodec.buildDataSubAtom(typeIndicator: 1, value: Data("Free Prefix Title".utf8))
            let ilst = makeBox(type: "ilst", payload: makeBox(type: "©nam", payload: titleData))

            var metaPayload = Data([0, 0, 0, 0]) // FullBox version=0 flags=0
            if metaPrefixFree {
                metaPayload.append(makeBox(type: "free", payload: Data(repeating: 0, count: 8)))
            }
            metaPayload.append(hdlr)
            metaPayload.append(ilst)
            let meta = makeBox(type: "meta", payload: metaPayload)
            let udta = makeBox(type: "udta", payload: meta)

            let mdatPayload = Data(repeating: 0x55, count: 64)

            func buildMoov(chunkOffset: UInt32) -> Data {
                var stcoPayload = Data([0, 0, 0, 0, 0, 0, 0, 1])
                var offBE = chunkOffset.bigEndian
                withUnsafeBytes(of: &offBE) { stcoPayload.append(contentsOf: $0) }
                let stco = makeBox(type: "stco", payload: stcoPayload)
                let stbl = makeBox(type: "stbl", payload: stco)
                let minf = makeBox(type: "minf", payload: stbl)
                let mdia = makeBox(type: "mdia", payload: minf)
                let trak = makeBox(type: "trak", payload: mdia)
                var moovPayload = Data()
                moovPayload.append(mvhd)
                moovPayload.append(trak)
                if nestedSizeZeroInsideMoov {
                    // Malformed size32 == 0 inside moov
                    moovPayload.append(Data([0, 0, 0, 0]))
                    moovPayload.append(Data("udta".utf8))
                    moovPayload.append(meta)
                } else {
                    moovPayload.append(udta)
                }
                return makeBox(type: "moov", payload: moovPayload)
            }

            let probeMoov = buildMoov(chunkOffset: 0)
            let exactMdatPayloadStart = UInt32(ftyp.count + probeMoov.count + 8)
            let finalMoov = buildMoov(chunkOffset: exactMdatPayloadStart)
            let mdat = makeBox(type: "mdat", payload: mdatPayload)

            var file = Data()
            file.append(ftyp)
            file.append(finalMoov)
            file.append(mdat)
            return file
        }

        // 1) Nested size32 == 0 inside moov MUST be rejected
        let badNested = makeMP4WithCustomMoov(metaPrefixFree: false, nestedSizeZeroInsideMoov: true)
        XCTAssertThrowsError(try MP4TagCodec.validateContainerForRewrite(data: badNested))
        let dummyTrack = Track(filePath: "/tmp/t.m4a", format: .aac, title: "Updated")
        XCTAssertThrowsError(try MP4TagCodec.writeMP4(originalData: badNested, track: dummyTrack, artworks: []))

        // 2) FullBox `meta` starting with `free` before `hdlr`/`ilst` reads, inspects, and writes cleanly
        let freeMetaData = makeMP4WithCustomMoov(metaPrefixFree: true, nestedSizeZeroInsideMoov: false)
        let (readTrack, _) = try MP4TagCodec.readMP4(data: freeMetaData, url: URL(fileURLWithPath: "/tmp/free.m4a"))
        XCTAssertEqual(readTrack.title, "Free Prefix Title")
        let rawFrames = MP4TagCodec.inspectMP4RawFrames(data: freeMetaData)
        XCTAssertTrue(rawFrames.contains { $0.frameID == "©nam" && $0.value == "Free Prefix Title" })

        // 3) UInt16 > 65535 clamping in trackNumber / trackTotal / discNumber / discTotal + non-zero Data slice startIndex
        var clampedTrack = readTrack
        clampedTrack.title = "Sliced Rewrite"
        clampedTrack.trackNumber = 99_999
        clampedTrack.trackTotal = 120_000
        clampedTrack.discNumber = 70_000
        clampedTrack.discTotal = 80_000

        let prefixed = Data([0xAA, 0xBB, 0xCC, 0xDD]) + freeMetaData
        let sliced = prefixed.dropFirst(4)
        XCTAssertEqual(sliced.startIndex, 4)

        try MP4TagCodec.validateContainerForRewrite(data: sliced)
        let (slicedRead, _) = try MP4TagCodec.readMP4(data: sliced, url: URL(fileURLWithPath: "/tmp/sliced.m4a"))
        XCTAssertEqual(slicedRead.title, "Free Prefix Title")
        let slicedFrames = MP4TagCodec.inspectMP4RawFrames(data: sliced)
        XCTAssertFalse(slicedFrames.isEmpty)

        let rewritten = try MP4TagCodec.writeMP4(originalData: sliced, track: clampedTrack, artworks: [])
        let (reparsed, _) = try MP4TagCodec.readMP4(data: rewritten, url: URL(fileURLWithPath: "/tmp/sliced.m4a"))
        XCTAssertEqual(reparsed.title, "Sliced Rewrite")
        // Two bytes cannot hold more. Nobody believes such a number, so it is not shown.
        let highest = Data([0x00, 0x00, 0xFF, 0xFF, 0xFF, 0xFF])
        XCTAssertEqual(rewritten.ranges(of: highest).count, 2)
        XCTAssertNil(reparsed.trackNumber)
        XCTAssertNil(reparsed.discTotal)
    }

    func testOggOpusRejectsMultiplexedAndCorruptCRCAndPreservesNonZeroBOSSequence() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("sk-waven-ogg-hard-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let opusURL = dir.appendingPathComponent("valid.opus")
        try makeSyntheticOpusFile(at: opusURL)
        let validData = try Data(contentsOf: opusURL)
        let basePages = try OggOpusCodec.parsePages(from: validData)
        XCTAssertEqual(basePages.count, 3)

        let editTrack = Track(filePath: opusURL.path, format: .opus, title: "Hardened Opus", artists: ["Bill Evans"])

        // 1) Multiplexed stream (extra page with different serial number) MUST be rejected
        var extraStreamPage = basePages[2]
        extraStreamPage.serialNumber = 0xDEAD_BEEF
        var multiplexed = Data(validData)
        multiplexed.append(extraStreamPage.serializeWithValidCRC())
        XCTAssertThrowsError(try OggOpusCodec.writeOggOrOpus(originalData: multiplexed, track: editTrack, artworks: []))

        // 2) Corrupt page CRC (1-byte flip in audio payload without updating CRC) MUST be rejected
        var corruptData = validData
        corruptData[corruptData.count - 1] ^= 0xFF
        XCTAssertThrowsError(try OggOpusCodec.writeOggOrOpus(originalData: corruptData, track: editTrack, artworks: []))

        // 3) Non-zero BOS sequence number (including UInt32.max wrap) is preserved cleanly without overflow trap
        var wrappedStream = Data()
        var p0 = basePages[0]; p0.sequenceNumber = UInt32.max
        var p1 = basePages[1]; p1.sequenceNumber = 0
        var p2 = basePages[2]; p2.sequenceNumber = 1
        wrappedStream.append(p0.serializeWithValidCRC())
        wrappedStream.append(p1.serializeWithValidCRC())
        wrappedStream.append(p2.serializeWithValidCRC())

        let rewritten = try OggOpusCodec.writeOggOrOpus(originalData: wrappedStream, track: editTrack, artworks: [])
        let rewrittenPages = try OggOpusCodec.parsePages(from: rewritten)
        XCTAssertEqual(rewrittenPages.count, 3)
        XCTAssertEqual(rewrittenPages[0].sequenceNumber, UInt32.max)
        XCTAssertEqual(rewrittenPages[1].sequenceNumber, 0)
        XCTAssertEqual(rewrittenPages[2].sequenceNumber, 1)
        let (reRead, _) = try OggOpusCodec.readOggOrOpus(data: rewritten, url: opusURL)
        XCTAssertEqual(reRead.title, "Hardened Opus")
    }

    func testFileOrganizerResilientRollbackCaseInsensitiveAPFSSplitAndHiddenAudioProtection() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory
            .appendingPathComponent("sk-waven-org-hard-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }

        // 1) Resilient rollback continues past individual failure and restores earlier completed moves
        let src1 = root.appendingPathComponent("src/a.flac")
        let dst1 = root.appendingPathComponent("dst/a.flac")
        let src2 = root.appendingPathComponent("src/b.flac")
        let dst2 = root.appendingPathComponent("dst/b.flac")
        try fm.createDirectory(at: dst1.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("audio-a".utf8).write(to: dst1)
        // dst2 intentionally does NOT exist -> triggers rollback error on move 2, MUST still roll back move 1!
        let failures = FileOrganizer.rollbackCompletedMoves([
            FileMoveRecord(trackID: UUID(), sourcePath: src1.path, destinationPath: dst1.path),
            FileMoveRecord(trackID: UUID(), sourcePath: src2.path, destinationPath: dst2.path)
        ])
        XCTAssertEqual(failures.count, 1)
        XCTAssertTrue(fm.fileExists(atPath: src1.path), "Earlier move MUST still be rolled back after later move fails rollback")
        XCTAssertFalse(fm.fileExists(atPath: dst1.path))

        // 2) Case-insensitive APFS split check: Album/01.flac -> DestA and album/02.flac -> DestB must NOT move cover.jpg
        let albumDir = root.appendingPathComponent("Album", isDirectory: true)
        try fm.createDirectory(at: albumDir, withIntermediateDirectories: true)
        let f1 = albumDir.appendingPathComponent("01.flac")
        let f2 = albumDir.appendingPathComponent("02.flac")
        let cover = albumDir.appendingPathComponent("cover.jpg")
        try Data("t1".utf8).write(to: f1)
        try Data("t2".utf8).write(to: f2)
        try Data("jpg".utf8).write(to: cover)

        let lowerAlbumPathF2 = root.appendingPathComponent("album/02.flac").path
        let destA = root.appendingPathComponent("DestA/01.flac")
        let destB = root.appendingPathComponent("DestB/02.flac")

        let previewSplitSidecars = FileOrganizer.previewSidecarMoves(for: [
            OrganizePlanItem(trackID: UUID(), sourcePath: f1.path, destinationPath: destA.path, willChange: true, collisionResolved: false),
            OrganizePlanItem(trackID: UUID(), sourcePath: lowerAlbumPathF2, destinationPath: destB.path, willChange: true, collisionResolved: false)
        ])
        XCTAssertTrue(previewSplitSidecars.isEmpty, "Case-only source directory spelling split must NOT move shared sidecars")

        _ = try FileOrganizer.executeMoves([
            FileMoveRecord(trackID: UUID(), sourcePath: f1.path, destinationPath: destA.path),
            FileMoveRecord(trackID: UUID(), sourcePath: lowerAlbumPathF2, destinationPath: destB.path)
        ], preserveAlbumSidecars: true)
        XCTAssertTrue(fm.fileExists(atPath: cover.path), "cover.jpg must stay behind on ambiguous case-insensitive split")

        // 3) Hidden audio file in source directory prevents moving sibling sidecars
        let hiddenDir = root.appendingPathComponent("HiddenAlbum", isDirectory: true)
        try fm.createDirectory(at: hiddenDir, withIntermediateDirectories: true)
        let visibleAudio = hiddenDir.appendingPathComponent("01.flac")
        let hiddenAudio = hiddenDir.appendingPathComponent(".02_hidden.flac")
        let booklet = hiddenDir.appendingPathComponent("booklet.pdf")
        try Data("v".utf8).write(to: visibleAudio)
        try Data("h".utf8).write(to: hiddenAudio)
        try Data("pdf".utf8).write(to: booklet)

        let hiddenDest = root.appendingPathComponent("HiddenDest/01.flac")
        _ = try FileOrganizer.executeMoves([
            FileMoveRecord(trackID: UUID(), sourcePath: visibleAudio.path, destinationPath: hiddenDest.path)
        ], preserveAlbumSidecars: true)
        XCTAssertTrue(fm.fileExists(atPath: booklet.path), "Hidden remaining audio file must keep album sidecars in place")
    }
}

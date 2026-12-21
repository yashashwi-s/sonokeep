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
}

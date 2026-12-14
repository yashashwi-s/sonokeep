import CryptoKit
import Foundation
import XCTest
@testable import SonoKeepCore
@testable import SonoKeepMetadata

final class RawTagInspectorTests: XCTestCase {

    // MARK: - Binary Test Fixtures

    private func makeFLACWithDuplicatesAndPicture(at url: URL) throws {
        // Minimal valid FLAC: fLaC + STREAMINFO + VORBIS_COMMENT (with duplicate ARTIST) + PICTURE + audio payload
        var data = Data("fLaC".utf8)

        // Block 0: STREAMINFO (type 0, length 34, not last)
        var streamInfo = Data(repeating: 0, count: 34)
        streamInfo[0] = 0x10; streamInfo[1] = 0x00 // min block 4096
        streamInfo[2] = 0x10; streamInfo[3] = 0x00 // max block 4096
        // sampleRate 44100 (0x0AC44), 2ch (1), 16-bit (15), totalSamples 44100
        streamInfo[10] = 0x0A
        streamInfo[11] = 0xC4
        streamInfo[12] = 0x42
        streamInfo[13] = 0xF0
        streamInfo[16] = 0xAC
        streamInfo[17] = 0x44
        data.append(0x00) // not last, type 0
        data.append(contentsOf: [0x00, 0x00, 0x22])
        data.append(streamInfo)

        // Block 1: VORBIS_COMMENT (type 4, not last) with duplicate ARTIST tags
        var vc = Data()
        let vendor = Data("reference libFLAC 1.4.3".utf8)
        vc.append(uint32LE(UInt32(vendor.count)))
        vc.append(vendor)
        let comments = [
            "TITLE=Blue in Green",
            "ARTIST=Miles Davis",
            "ARTIST=Bill Evans",
            "ALBUM=Kind of Blue",
            "COMMENT=Original press"
        ]
        vc.append(uint32LE(UInt32(comments.count)))
        for c in comments {
            let b = Data(c.utf8)
            vc.append(uint32LE(UInt32(b.count)))
            vc.append(b)
        }
        data.append(0x04) // not last, type 4
        data.append(UInt8((vc.count >> 16) & 0xFF))
        data.append(UInt8((vc.count >> 8) & 0xFF))
        data.append(UInt8(vc.count & 0xFF))
        data.append(vc)

        // Block 2: PICTURE (type 6, LAST = 0x86) containing deterministic opaque bytes
        var pic = Data()
        pic.append(uint32BE(3)) // Front cover
        let mime = Data("image/png".utf8)
        pic.append(uint32BE(UInt32(mime.count)))
        pic.append(mime)
        pic.append(uint32BE(0)) // desc len
        pic.append(uint32BE(1)); pic.append(uint32BE(1)); pic.append(uint32BE(24)); pic.append(uint32BE(0))
        let fakePNG = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0xDE, 0xAD, 0xBE, 0xEF])
        pic.append(uint32BE(UInt32(fakePNG.count)))
        pic.append(fakePNG)
        data.append(0x86) // LAST, type 6
        data.append(UInt8((pic.count >> 16) & 0xFF))
        data.append(UInt8((pic.count >> 8) & 0xFF))
        data.append(UInt8(pic.count & 0xFF))
        data.append(pic)

        // Deterministic fake audio frames
        data.append(Data([0xFF, 0xF8, 0x69, 0x02, 0x00, 0xAA, 0xBB, 0xCC, 0xDD, 0xEE]))
        try data.write(to: url, options: .atomic)
    }

    private func makeMP3WithID3v24AndOpaqueFrames(at url: URL) throws {
        var frames = Data()

        func appendFrame(id: String, payload: Data) {
            frames.append(Data(id.utf8))
            let sz = UInt32(payload.count)
            frames.append(contentsOf: [
                UInt8((sz >> 21) & 0x7F),
                UInt8((sz >> 14) & 0x7F),
                UInt8((sz >> 7) & 0x7F),
                UInt8(sz & 0x7F)
            ])
            frames.append(contentsOf: [0x00, 0x00])
            frames.append(payload)
        }

        // TIT2 (UTF-8)
        appendFrame(id: "TIT2", payload: Data([0x03]) + Data("So What".utf8))
        // TPE1 (UTF-8)
        appendFrame(id: "TPE1", payload: Data([0x03]) + Data("Miles Davis".utf8))
        // Duplicate TXXX frames
        appendFrame(id: "TXXX", payload: Data([0x03]) + Data("LABEL".utf8) + Data([0x00]) + Data("Columbia".utf8))
        appendFrame(id: "TXXX", payload: Data([0x03]) + Data("PRESSING".utf8) + Data([0x00]) + Data("1959 Mono".utf8))
        // Opaque PRIV binary frame that MUST stay byte-for-byte untouched!
        let privPayload = Data("com.sonokeep.test".utf8) + Data([0x00, 0x01, 0x02, 0xFE, 0xFF, 0x42])
        appendFrame(id: "PRIV", payload: privPayload)
        // Opaque APIC binary frame that MUST stay byte-for-byte untouched!
        let apicPayload = Data([0x00]) + Data("image/jpeg".utf8) + Data([0x00, 0x03, 0x00, 0xFF, 0xD8, 0xFF, 0xE0, 0x11, 0x22])
        appendFrame(id: "APIC", payload: apicPayload)

        var file = Data([0x49, 0x44, 0x33, 0x04, 0x00, 0x00]) // ID3v2.4.0
        let totalSz = UInt32(frames.count)
        file.append(contentsOf: [
            UInt8((totalSz >> 21) & 0x7F),
            UInt8((totalSz >> 14) & 0x7F),
            UInt8((totalSz >> 7) & 0x7F),
            UInt8(totalSz & 0x7F)
        ])
        file.append(frames)

        // Minimal valid MPEG1 Layer III frame (44.1 kHz, 128 kbps, stereo = 417 bytes)
        var mpegFrame = Data([0xFF, 0xFB, 0x90, 0x00])
        mpegFrame.append(Data(repeating: 0x55, count: 413))
        file.append(mpegFrame)
        file.append(mpegFrame)
        try file.write(to: url, options: .atomic)
    }

    private func sha256Hex(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private func uint32LE(_ v: UInt32) -> Data {
        Data([UInt8(v & 0xFF), UInt8((v >> 8) & 0xFF), UInt8((v >> 16) & 0xFF), UInt8((v >> 24) & 0xFF)])
    }

    private func uint32BE(_ v: UInt32) -> Data {
        Data([UInt8((v >> 24) & 0xFF), UInt8((v >> 16) & 0xFF), UInt8((v >> 8) & 0xFF), UInt8(v & 0xFF)])
    }

    // MARK: - C3 Tests

    func testFLACRawInspectionDuplicateOccurrencesReadOnlyAndBytePreservingEditWithRollback() throws {
        let dir = try TestAudioFixtures.makeTempDirectory(prefix: "Wave3RawFLAC")
        defer { try? FileManager.default.removeItem(at: dir) }

        let flacURL = dir.appendingPathComponent("kind-of-blue.flac")
        try makeFLACWithDuplicatesAndPicture(at: flacURL)
        let originalBytes = try Data(contentsOf: flacURL)
        let originalHash = sha256Hex(originalBytes)

        // 1. Read-Only inspection exposes duplicates, encoding, opaque PICTURE, and disables editing
        let roReport = RawTagInspectorCodec.inspect(url: flacURL, policy: .neverModifyFiles)
        XCTAssertEqual(roReport.containerKind, .vorbisFLAC)
        XCTAssertFalse(roReport.canEditInSafeMode)
        XCTAssertNotNil(roReport.readOnlyReason)

        let artists = roReport.frames.filter { $0.frameIdentifier == "ARTIST" }
        XCTAssertEqual(artists.count, 2)
        XCTAssertEqual(artists[0].occurrenceIndex, 1)
        XCTAssertEqual(artists[0].duplicateCount, 2)
        XCTAssertEqual(artists[0].rawValue, "Miles Davis")
        XCTAssertEqual(artists[1].occurrenceIndex, 2)
        XCTAssertEqual(artists[1].rawValue, "Bill Evans")

        let picFrame = try XCTUnwrap(roReport.frames.first(where: { $0.frameIdentifier == "PICTURE" }))
        XCTAssertTrue(picFrame.isBinaryOpaque)
        XCTAssertFalse(picFrame.isEditable)

        // 2. Read-Only policy MUST reject any write attempt and leave bytes identical
        let writer = SafeTagWriter(snapshotDirectory: dir.appendingPathComponent("Snaps"), backupMode: .tagRegionOnly)
        var track = Track(filePath: flacURL.path, format: .flac, title: "Blue in Green")
        XCTAssertThrowsError(try RawTagInspectorCodec.applySafeChanges(
            to: track,
            changes: [RawTagStagedChange(kind: .modify, frameIdentifier: "ARTIST", occurrenceIndex: 2, beforeValue: "Bill Evans", afterValue: "Wynton Kelly")],
            safeTagWriter: writer,
            policy: .neverModifyFiles
        ))
        XCTAssertEqual(sha256Hex(try Data(contentsOf: flacURL)), originalHash)

        // 3. Safe Tag Writing: modify duplicate #2, delete COMMENT, add CATALOGNUMBER in one batch
        let safeReport = RawTagInspectorCodec.inspect(url: flacURL, policy: .canWriteTags)
        XCTAssertTrue(safeReport.canEditInSafeMode)

        let batch: [RawTagStagedChange] = [
            RawTagStagedChange(kind: .modify, frameIdentifier: "ARTIST", occurrenceIndex: 2, beforeValue: "Bill Evans", afterValue: "Wynton Kelly"),
            RawTagStagedChange(kind: .delete, frameIdentifier: "COMMENT", occurrenceIndex: 1, beforeValue: "Original press", afterValue: nil),
            RawTagStagedChange(kind: .add, frameIdentifier: "CATALOGNUMBER", occurrenceIndex: 1, beforeValue: nil, afterValue: "CL 1355")
        ]
        let writeResult = try RawTagInspectorCodec.applySafeChanges(
            to: track,
            changes: batch,
            safeTagWriter: writer,
            policy: .canWriteTags
        )

        // Verify post-write raw read-back AND untouched PICTURE + audio bytes
        let updatedArtists = writeResult.updatedReport.frames.filter { $0.frameIdentifier == "ARTIST" }
        XCTAssertEqual(updatedArtists.map(\.rawValue), ["Miles Davis", "Wynton Kelly"])
        XCTAssertFalse(writeResult.updatedReport.frames.contains(where: { $0.frameIdentifier == "COMMENT" }))
        XCTAssertTrue(writeResult.updatedReport.frames.contains(where: { $0.frameIdentifier == "CATALOGNUMBER" && $0.rawValue == "CL 1355" }))
        let preservedPic = try XCTUnwrap(writeResult.updatedReport.frames.first(where: { $0.frameIdentifier == "PICTURE" }))
        XCTAssertEqual(preservedPic.binaryPayloadByteCount, picFrame.binaryPayloadByteCount)
        let afterBytes = try Data(contentsOf: flacURL)
        XCTAssertNotNil(afterBytes.range(of: Data([0xDE, 0xAD, 0xBE, 0xEF])))
        XCTAssertEqual(afterBytes.suffix(10), Data([0xFF, 0xF8, 0x69, 0x02, 0x00, 0xAA, 0xBB, 0xCC, 0xDD, 0xEE]))

        // 4. Verified rollback restores exact original file bytes!
        _ = try writer.restoreTransaction(writeResult.transaction, policy: .canWriteTags)
        XCTAssertEqual(sha256Hex(try Data(contentsOf: flacURL)), originalHash)
        track.cueSheetPath = "/Music/album.cue"
        let cueReport = RawTagInspectorCodec.inspect(url: flacURL, cueSheetPath: track.cueSheetPath, policy: .canWriteTags)
        XCTAssertFalse(cueReport.canEditInSafeMode)
    }

    func testMP3ID3v24RawEditPreservesBinaryPRIVAndAPICVerbatimAndRollsBack() throws {
        let dir = try TestAudioFixtures.makeTempDirectory(prefix: "Wave3RawMP3")
        defer { try? FileManager.default.removeItem(at: dir) }

        let mp3URL = dir.appendingPathComponent("so-what.mp3")
        try makeMP3WithID3v24AndOpaqueFrames(at: mp3URL)
        let originalBytes = try Data(contentsOf: mp3URL)
        let originalHash = sha256Hex(originalBytes)

        let report = RawTagInspectorCodec.inspect(url: mp3URL, policy: .canWriteTags)
        XCTAssertEqual(report.containerKind, .id3v24)
        XCTAssertTrue(report.canEditInSafeMode)
        XCTAssertEqual(report.frames.filter { $0.frameIdentifier == "TXXX" }.count, 2)
        XCTAssertTrue(report.frames.first(where: { $0.frameIdentifier == "PRIV" })?.isBinaryOpaque == true)
        XCTAssertTrue(report.frames.first(where: { $0.frameIdentifier == "APIC" })?.isBinaryOpaque == true)

        let writer = SafeTagWriter(snapshotDirectory: dir.appendingPathComponent("Snaps"), backupMode: .tagRegionOnly)
        let track = Track(filePath: mp3URL.path, format: .mp3, title: "So What")

        let writeResult = try RawTagInspectorCodec.applySafeChanges(
            to: track,
            changes: [
                RawTagStagedChange(kind: .modify, frameIdentifier: "TIT2", occurrenceIndex: 1, beforeValue: "So What", afterValue: "So What (Master Take)"),
                RawTagStagedChange(kind: .modify, frameIdentifier: "TXXX", occurrenceIndex: 2, descriptionKey: "PRESSING", beforeValue: "1959 Mono", afterValue: "1959 6-Eye Mono")
            ],
            safeTagWriter: writer,
            policy: .canWriteTags
        )

        XCTAssertEqual(writeResult.updatedReport.frames.first(where: { $0.frameIdentifier == "TIT2" })?.rawValue, "So What (Master Take)")
        let txxxValues = writeResult.updatedReport.frames.filter { $0.frameIdentifier == "TXXX" }.map(\.rawValue)
        XCTAssertEqual(txxxValues, ["Columbia", "1959 6-Eye Mono"])

        // Binary PRIV & APIC payloads must remain byte-for-byte intact!
        let writtenBytes = try Data(contentsOf: mp3URL)
        XCTAssertNotNil(writtenBytes.range(of: Data([0x00, 0x01, 0x02, 0xFE, 0xFF, 0x42])))
        XCTAssertNotNil(writtenBytes.range(of: Data([0xFF, 0xD8, 0xFF, 0xE0, 0x11, 0x22])))

        // Rollback restores original MP3 byte-for-byte
        _ = try writer.restoreTransaction(writeResult.transaction, policy: .canWriteTags)
        XCTAssertEqual(sha256Hex(try Data(contentsOf: mp3URL)), originalHash)
    }

    func testOfflineFileReportsReadOnlySafely() {
        let missing = URL(fileURLWithPath: "/nonexistent/sonokeep/offline-file.flac")
        let report = RawTagInspectorCodec.inspect(url: missing, isOffline: true, policy: .canWriteTags)
        XCTAssertFalse(report.canEditInSafeMode)
        XCTAssertTrue(report.frames.isEmpty)
        XCTAssertNotNil(report.readOnlyReason)
    }

    func testFLACPreservesExactUntouchedKeyCasingAndRejectsMultipleVorbisBlocks() throws {
        let dir = try TestAudioFixtures.makeTempDirectory(prefix: "Wave3RawStrictFLAC")
        defer { try? FileManager.default.removeItem(at: dir) }

        // 1. FLAC with mixed-case untouched key "ReplayGain_Track_Gain"
        let mixedURL = dir.appendingPathComponent("mixed-case.flac")
        var data = Data("fLaC".utf8)
        var si = Data(repeating: 0, count: 34)
        si[0] = 0x10; si[2] = 0x10; si[10] = 0x0A; si[11] = 0xC4; si[12] = 0x42; si[13] = 0xF0; si[16] = 0xAC; si[17] = 0x44
        data.append(0x00); data.append(contentsOf: [0x00, 0x00, 0x22]); data.append(si)

        func makeVCBlock(_ comments: [String], isLast: Bool) -> Data {
            var vc = Data()
            let vendor = Data("libFLAC".utf8)
            vc.append(uint32LE(UInt32(vendor.count))); vc.append(vendor)
            vc.append(uint32LE(UInt32(comments.count)))
            for c in comments {
                let b = Data(c.utf8)
                vc.append(uint32LE(UInt32(b.count))); vc.append(b)
            }
            var blk = Data([isLast ? 0x84 : 0x04])
            blk.append(UInt8((vc.count >> 16) & 0xFF))
            blk.append(UInt8((vc.count >> 8) & 0xFF))
            blk.append(UInt8(vc.count & 0xFF))
            blk.append(vc)
            return blk
        }

        let audioTail = Data([0xFF, 0xF8, 0x69, 0x02, 0x00, 0x10, 0x20, 0x30])
        var singleBlock = data
        singleBlock.append(makeVCBlock(["TITLE=Nardis", "ReplayGain_Track_Gain=-6.10 dB"], isLast: true))
        singleBlock.append(audioTail)
        try singleBlock.write(to: mixedURL, options: .atomic)

        let writer = SafeTagWriter(snapshotDirectory: dir.appendingPathComponent("Snaps"), backupMode: .tagRegionOnly)
        var track = Track(filePath: mixedURL.path, format: .flac, title: "Nardis", rating: 90, playCount: 14, isLoved: true)
        track.isSkippedInAutomation = true
        track.resumePositionSeconds = 123.5
        track.userEditedFields = ["comment"]
        track.hasLegacyMetadataGuard = true

        let res = try RawTagInspectorCodec.applySafeChanges(
            to: track,
            changes: [RawTagStagedChange(kind: .modify, frameIdentifier: "TITLE", occurrenceIndex: 1, beforeValue: "Nardis", afterValue: "Nardis (Live)")],
            safeTagWriter: writer,
            policy: .canWriteTags
        )
        // Untouched mixed-case key MUST preserve exact original casing!
        XCTAssertTrue(res.updatedReport.frames.contains(where: { $0.frameIdentifier == "ReplayGain_Track_Gain" }))
        // Snapshot MUST retain all library-only metadata!
        let snapPrev = try XCTUnwrap(res.transaction.snapshots.first?.previousTrack)
        XCTAssertEqual(snapPrev.rating, 90)
        XCTAssertEqual(snapPrev.playCount, 14)
        XCTAssertTrue(snapPrev.isLoved)
        XCTAssertTrue(snapPrev.isSkippedInAutomation)
        XCTAssertEqual(snapPrev.resumePositionSeconds, 123.5)
        XCTAssertEqual(snapPrev.userEditedFields, ["comment"])
        XCTAssertTrue(snapPrev.hasLegacyMetadataGuard)

        // 2. FLAC with 2 VORBIS_COMMENT blocks MUST stay strictly read-only!
        let multiVCURL = dir.appendingPathComponent("multi-vc.flac")
        var multiData = data
        multiData.append(makeVCBlock(["TITLE=One"], isLast: false))
        multiData.append(makeVCBlock(["ARTIST=Two"], isLast: true))
        multiData.append(audioTail)
        try multiData.write(to: multiVCURL, options: .atomic)
        let multiReport = RawTagInspectorCodec.inspect(url: multiVCURL, policy: .canWriteTags)
        XCTAssertFalse(multiReport.canEditInSafeMode)
        XCTAssertNotNil(multiReport.readOnlyReason)

        // 3. Offline track MUST be refused even when file exists on disk!
        var offlineTrack = track
        offlineTrack.isOffline = true
        XCTAssertThrowsError(try RawTagInspectorCodec.applySafeChanges(
            to: offlineTrack,
            changes: [RawTagStagedChange(kind: .modify, frameIdentifier: "TITLE", occurrenceIndex: 1, beforeValue: "Nardis (Live)", afterValue: "Nope")],
            safeTagWriter: writer,
            policy: .canWriteTags
        ))
    }

    func testMP3WithUnsyncOrStackedID3HeadersRemainsReadOnly() throws {
        let dir = try TestAudioFixtures.makeTempDirectory(prefix: "Wave3RawStrictMP3")
        defer { try? FileManager.default.removeItem(at: dir) }

        // Global unsynchronisation flag (0x80) -> MUST be strictly read-only
        let unsyncURL = dir.appendingPathComponent("unsync.mp3")
        var unsyncFile = Data([0x49, 0x44, 0x33, 0x04, 0x00, 0x80, 0x00, 0x00, 0x00, 0x00])
        unsyncFile.append(Data([0xFF, 0xFB, 0x90, 0x00]) + Data(repeating: 0x00, count: 413))
        try unsyncFile.write(to: unsyncURL, options: .atomic)

        let unsyncReport = RawTagInspectorCodec.inspect(url: unsyncURL, policy: .canWriteTags)
        XCTAssertFalse(unsyncReport.canEditInSafeMode)
        XCTAssertNotNil(unsyncReport.readOnlyReason)

        // Stacked ID3v2 headers -> MUST be strictly read-only
        let stackedURL = dir.appendingPathComponent("stacked.mp3")
        var stacked = Data([0x49, 0x44, 0x33, 0x04, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00])
        stacked.append(Data([0x49, 0x44, 0x33, 0x03, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00]))
        stacked.append(Data([0xFF, 0xFB, 0x90, 0x00]) + Data(repeating: 0x00, count: 413))
        try stacked.write(to: stackedURL, options: .atomic)

        let stackedReport = RawTagInspectorCodec.inspect(url: stackedURL, policy: .canWriteTags)
        XCTAssertFalse(stackedReport.canEditInSafeMode)
        XCTAssertNotNil(stackedReport.readOnlyReason)
    }

    func testPostWriteVerificationFailureReportsCleanRollbackWithoutFalseFailure() throws {
        let dir = try TestAudioFixtures.makeTempDirectory(prefix: "Wave3RawRollbackMsg")
        defer { try? FileManager.default.removeItem(at: dir) }

        let flacURL = dir.appendingPathComponent("rollback-check.flac")
        try makeFLACWithDuplicatesAndPicture(at: flacURL)
        let originalHash = sha256Hex(try Data(contentsOf: flacURL))
        let writer = SafeTagWriter(snapshotDirectory: dir.appendingPathComponent("Snaps"), backupMode: .tagRegionOnly)
        let track = Track(filePath: flacURL.path, format: .flac, title: "Blue in Green")

        RawTagInspectorCodec.simulatePostWriteVerificationFailureForTesting = true
        defer { RawTagInspectorCodec.simulatePostWriteVerificationFailureForTesting = false }

        do {
            _ = try RawTagInspectorCodec.applySafeChanges(
                to: track,
                changes: [RawTagStagedChange(kind: .modify, frameIdentifier: "TITLE", occurrenceIndex: 1, beforeValue: "Blue in Green", afterValue: "Changed")],
                safeTagWriter: writer,
                policy: .canWriteTags
            )
            XCTFail("Expected simulated post-write verification failure")
        } catch {
            let msg = error.localizedDescription
            XCTAssertTrue(msg.contains("rolled back cleanly"), "Clean rollback must report clean rollback, got: \(msg)")
            XCTAssertFalse(msg.contains("AND rollback failed"), "Clean rollback must NEVER be wrapped as rollback failed: \(msg)")
        }
        XCTAssertEqual(sha256Hex(try Data(contentsOf: flacURL)), originalHash, "Original bytes must be restored verbatim")
    }

    func testStaleBeforeValueAbortsWithoutModifyingDisk() throws {
        let dir = try TestAudioFixtures.makeTempDirectory(prefix: "Wave3RawStaleGuard")
        defer { try? FileManager.default.removeItem(at: dir) }

        let flacURL = dir.appendingPathComponent("stale-check.flac")
        try makeFLACWithDuplicatesAndPicture(at: flacURL)
        let originalHash = sha256Hex(try Data(contentsOf: flacURL))
        let writer = SafeTagWriter(snapshotDirectory: dir.appendingPathComponent("Snaps"), backupMode: .tagRegionOnly)
        let track = Track(filePath: flacURL.path, format: .flac, title: "Blue in Green")

        do {
            _ = try RawTagInspectorCodec.applySafeChanges(
                to: track,
                changes: [RawTagStagedChange(kind: .modify, frameIdentifier: "TITLE", occurrenceIndex: 1, beforeValue: "WRONG STALE TITLE", afterValue: "Overwritten")],
                safeTagWriter: writer,
                policy: .canWriteTags
            )
            XCTFail("Mismatched beforeValue must abort before touching disk")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("no longer matches"))
        }
        XCTAssertEqual(sha256Hex(try Data(contentsOf: flacURL)), originalHash)
    }

    func testFLACPictureBeforeVorbisCommentPreservesOrderAndOpaqueSHA256AndRejectsInvalidUTF8() throws {
        let dir = try TestAudioFixtures.makeTempDirectory(prefix: "Wave3RawFLACOrderUTF8")
        defer { try? FileManager.default.removeItem(at: dir) }

        var streamInfo = Data(repeating: 0, count: 34)
        streamInfo[0] = 0x10; streamInfo[2] = 0x10; streamInfo[10] = 0x0A; streamInfo[11] = 0xC4; streamInfo[12] = 0x42; streamInfo[13] = 0xF0; streamInfo[16] = 0xAC; streamInfo[17] = 0x44

        func makeBlock(type: UInt8, payload: Data, isLast: Bool) -> Data {
            var b = Data([(isLast ? 0x80 : 0x00) | (type & 0x7F)])
            b.append(UInt8((payload.count >> 16) & 0xFF))
            b.append(UInt8((payload.count >> 8) & 0xFF))
            b.append(UInt8(payload.count & 0xFF))
            b.append(payload)
            return b
        }

        // Build minimal valid PICTURE payload
        var picPayload = Data()
        picPayload.append(contentsOf: [0, 0, 0, 3]) // Front cover
        let mime = Data("image/jpeg".utf8)
        picPayload.append(contentsOf: [0, 0, 0, UInt8(mime.count)])
        picPayload.append(mime)
        picPayload.append(contentsOf: [0, 0, 0, 0]) // description
        picPayload.append(contentsOf: [0, 0, 0, 1, 0, 0, 0, 1, 0, 0, 0, 24, 0, 0, 0, 0])
        let picImg = Data([0xFF, 0xD8, 0xFF, 0xE0, 0xAA, 0xBB, 0xCC, 0xDD])
        picPayload.append(contentsOf: [0, 0, 0, UInt8(picImg.count)])
        picPayload.append(picImg)

        var vcPayload = Data()
        let vendor = Data("libFLAC".utf8)
        vcPayload.append(uint32LE(UInt32(vendor.count))); vcPayload.append(vendor)
        vcPayload.append(uint32LE(1))
        let c1 = Data("TITLE=First Picture Layout".utf8)
        vcPayload.append(uint32LE(UInt32(c1.count))); vcPayload.append(c1)

        let audioTail = Data([0xFF, 0xF8, 0x69, 0x02, 0x00, 0x10, 0x20, 0x30])

        // 1. FLAC with PICTURE block BEFORE VORBIS_COMMENT block!
        let picFirstURL = dir.appendingPathComponent("pic-before-vc.flac")
        var picFirstData = Data("fLaC".utf8)
        picFirstData.append(makeBlock(type: 0, payload: streamInfo, isLast: false))
        picFirstData.append(makeBlock(type: 6, payload: picPayload, isLast: false))
        picFirstData.append(makeBlock(type: 4, payload: vcPayload, isLast: true))
        picFirstData.append(audioTail)
        try picFirstData.write(to: picFirstURL, options: .atomic)

        let pre = RawTagInspectorCodec.inspect(url: picFirstURL, policy: .canWriteTags)
        XCTAssertTrue(pre.canEditInSafeMode)
        XCTAssertEqual(pre.frames.first?.frameIdentifier, "PICTURE")
        let prePicSHA = try XCTUnwrap(pre.frames.first?.binarySHA256)

        let writer = SafeTagWriter(snapshotDirectory: dir.appendingPathComponent("Snaps"), backupMode: .tagRegionOnly)
        let track = Track(filePath: picFirstURL.path, format: .flac, title: "First Picture Layout")
        let res = try RawTagInspectorCodec.applySafeChanges(
            to: track,
            changes: [RawTagStagedChange(kind: .add, frameIdentifier: "CATALOGNUMBER", occurrenceIndex: 1, beforeValue: nil, afterValue: "RVG-1959")],
            safeTagWriter: writer,
            policy: .canWriteTags
        )
        XCTAssertEqual(res.updatedReport.frames.map(\.frameIdentifier), ["PICTURE", "TITLE", "CATALOGNUMBER"])
        XCTAssertEqual(res.updatedReport.frames.first?.binarySHA256, prePicSHA)

        // 2. FLAC with invalid UTF-8 bytes in VORBIS_COMMENT must be marked read-only!
        var badVC = Data()
        badVC.append(uint32LE(UInt32(vendor.count))); badVC.append(vendor)
        badVC.append(uint32LE(1))
        let badComment = Data("TITLE=".utf8) + Data([0xFF, 0xFE, 0x80])
        badVC.append(uint32LE(UInt32(badComment.count))); badVC.append(badComment)
        let badUTF8URL = dir.appendingPathComponent("bad-utf8.flac")
        var badData = Data("fLaC".utf8)
        badData.append(makeBlock(type: 0, payload: streamInfo, isLast: false))
        badData.append(makeBlock(type: 4, payload: badVC, isLast: true))
        badData.append(audioTail)
        try badData.write(to: badUTF8URL, options: .atomic)

        let badReport = RawTagInspectorCodec.inspect(url: badUTF8URL, policy: .canWriteTags)
        XCTAssertFalse(badReport.canEditInSafeMode, "Invalid UTF-8 Vorbis comments must remain strictly read-only")
        XCTAssertNotNil(badReport.readOnlyReason)

        // 3. M5 regression: PICTURE followed by an EMPTY VORBIS_COMMENT block (0 comments) must verify cleanly when adding first comment!
        var emptyVC = Data()
        emptyVC.append(uint32LE(UInt32(vendor.count))); emptyVC.append(vendor)
        emptyVC.append(uint32LE(0))
        let emptyAfterPicURL = dir.appendingPathComponent("pic-then-empty-vc.flac")
        var emptyAfterPicData = Data("fLaC".utf8)
        emptyAfterPicData.append(makeBlock(type: 0, payload: streamInfo, isLast: false))
        emptyAfterPicData.append(makeBlock(type: 6, payload: picPayload, isLast: false))
        emptyAfterPicData.append(makeBlock(type: 4, payload: emptyVC, isLast: true))
        emptyAfterPicData.append(audioTail)
        try emptyAfterPicData.write(to: emptyAfterPicURL, options: .atomic)

        let emptyPre = RawTagInspectorCodec.inspect(url: emptyAfterPicURL, policy: .canWriteTags)
        XCTAssertTrue(emptyPre.canEditInSafeMode)
        XCTAssertEqual(emptyPre.frames.map(\.frameIdentifier), ["PICTURE"])
        XCTAssertEqual(emptyPre.flacVorbisCommentInsertionFrameIndex, 1)

        let emptyTrack = Track(filePath: emptyAfterPicURL.path, format: .flac, title: "")
        let emptyRes = try RawTagInspectorCodec.applySafeChanges(
            to: emptyTrack,
            changes: [RawTagStagedChange(kind: .add, frameIdentifier: "TITLE", occurrenceIndex: 1, beforeValue: nil, afterValue: "First Comment After Picture")],
            safeTagWriter: writer,
            policy: .canWriteTags
        )
        XCTAssertEqual(emptyRes.updatedReport.frames.map(\.frameIdentifier), ["PICTURE", "TITLE"])
        XCTAssertEqual(emptyRes.updatedReport.frames.first?.binarySHA256, prePicSHA)
    }
}

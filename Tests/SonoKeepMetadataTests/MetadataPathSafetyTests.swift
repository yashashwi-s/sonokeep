import Foundation
import XCTest
@testable import SonoKeepCore
@testable import SonoKeepMetadata

final class MetadataPathSafetyTests: XCTestCase {

    // MARK: - CUE Sheet Album Folder Containment

    func testCueSheetKeepsRelativePathsInsideAlbumFolderAndRejectsExternalPaths() throws {
        let root = try TestAudioFixtures.makeTempDirectory(prefix: "CueFolderContainment")
        defer { try? FileManager.default.removeItem(at: root) }

        let albumDir = root.appendingPathComponent("Album", isDirectory: true)
        let discDir = albumDir.appendingPathComponent("CD1", isDirectory: true)
        let outsideDir = root.appendingPathComponent("Outside", isDirectory: true)
        try FileManager.default.createDirectory(at: discDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: outsideDir, withIntermediateDirectories: true)

        let validWav = discDir.appendingPathComponent("disc.wav")
        let besideWav = albumDir.appendingPathComponent("beside.wav")
        let outsideWav = outsideDir.appendingPathComponent("secret.wav")
        try TestAudioFixtures.writeSineWAV(to: validWav, durationSeconds: 2.0)
        try TestAudioFixtures.writeSineWAV(to: besideWav, durationSeconds: 2.0)
        try TestAudioFixtures.writeSineWAV(to: outsideWav, durationSeconds: 2.0)

        // User-maintained symlink inside the album folder pointing to audio stored elsewhere
        let symlinkWav = albumDir.appendingPathComponent("linked.wav")
        try FileManager.default.createSymbolicLink(at: symlinkWav, withDestinationURL: outsideWav)

        let cueURL = albumDir.appendingPathComponent("album.cue")

        // 1. Legitimate relative subfolder inside albumDir works for both existingAudioFiles and expandToVirtualTracks
        let validCue = """
        PERFORMER "Artist"
        TITLE "Album"
        FILE "CD1/disc.wav" WAVE
          TRACK 01 AUDIO
            TITLE "Opening"
            INDEX 01 00:00:00
        """
        let validSheet = try CueSheetEngine.parse(text: validCue, sheetPath: cueURL.path)
        let resolvedValid = CueSheetEngine.existingAudioFiles(in: validSheet, sheetURL: cueURL)
        XCTAssertEqual(resolvedValid.count, 1)
        XCTAssertEqual(resolvedValid.first?.standardizedFileURL.resolvingSymlinksInPath().path,
                       validWav.standardizedFileURL.resolvingSymlinksInPath().path)
        let expandedValid = try CueSheetEngine.expandToVirtualTracks(validSheet, audioURL: albumDir)
        XCTAssertEqual(expandedValid.count, 1)

        // 2. External absolute path or parent traversal NEVER opens Outside/secret.wav when not beside the sheet
        let absCue = """
        TITLE "Album"
        FILE "\(outsideWav.path)" WAVE
          TRACK 01 AUDIO
            TITLE "One"
            INDEX 01 00:00:00
        """
        let absSheet = try CueSheetEngine.parse(text: absCue, sheetPath: cueURL.path)
        XCTAssertTrue(CueSheetEngine.existingAudioFiles(in: absSheet, sheetURL: cueURL).isEmpty)
        XCTAssertThrowsError(try CueSheetEngine.expandToVirtualTracks(absSheet, audioURL: albumDir))
        XCTAssertThrowsError(try CueSheetEngine.expandToVirtualTracks(absSheet, audioURL: outsideWav))

        let parentCue = """
        TITLE "Album"
        FILE "../Outside/secret.wav" WAVE
          TRACK 01 AUDIO
            TITLE "One"
            INDEX 01 00:00:00
        """
        let parentSheet = try CueSheetEngine.parse(text: parentCue, sheetPath: cueURL.path)
        XCTAssertTrue(CueSheetEngine.existingAudioFiles(in: parentSheet, sheetURL: cueURL).isEmpty)
        XCTAssertThrowsError(try CueSheetEngine.expandToVirtualTracks(parentSheet, audioURL: albumDir))
        XCTAssertThrowsError(try CueSheetEngine.expandToVirtualTracks(parentSheet, audioURL: outsideWav))

        // 3. Legacy absolute Windows paths and parent-relative paths STILL find a file sitting right beside the sheet
        let legacyWinCue = """
        TITLE "Album"
        FILE "C:\\OldRips\\beside.wav" WAVE
          TRACK 01 AUDIO
            TITLE "One"
            INDEX 01 00:00:00
        """
        let legacyWinSheet = try CueSheetEngine.parse(text: legacyWinCue, sheetPath: cueURL.path)
        let resolvedWin = CueSheetEngine.existingAudioFiles(in: legacyWinSheet, sheetURL: cueURL)
        XCTAssertEqual(resolvedWin.map(\.lastPathComponent), ["beside.wav"])
        let expandedWin = try CueSheetEngine.expandToVirtualTracks(legacyWinSheet, audioURL: albumDir)
        XCTAssertEqual(expandedWin.count, 1)

        let legacyRelCue = """
        TITLE "Album"
        FILE "../OldAlbum/beside.wav" WAVE
          TRACK 01 AUDIO
            TITLE "One"
            INDEX 01 00:00:00
        """
        let legacyRelSheet = try CueSheetEngine.parse(text: legacyRelCue, sheetPath: cueURL.path)
        let resolvedRel = CueSheetEngine.existingAudioFiles(in: legacyRelSheet, sheetURL: cueURL)
        XCTAssertEqual(resolvedRel.map(\.lastPathComponent), ["beside.wav"])
        let expandedRel = try CueSheetEngine.expandToVirtualTracks(legacyRelSheet, audioURL: albumDir)
        XCTAssertEqual(expandedRel.count, 1)

        // 4. User's symlinked audio file inside the album folder still works
        let linkCue = """
        TITLE "Album"
        FILE "linked.wav" WAVE
          TRACK 01 AUDIO
            TITLE "One"
            INDEX 01 00:00:00
        """
        let linkSheet = try CueSheetEngine.parse(text: linkCue, sheetPath: cueURL.path)
        let resolvedLink = CueSheetEngine.existingAudioFiles(in: linkSheet, sheetURL: cueURL)
        XCTAssertEqual(resolvedLink.map(\.lastPathComponent), ["linked.wav"])
        let expandedLinkFromDir = try CueSheetEngine.expandToVirtualTracks(linkSheet, audioURL: albumDir)
        XCTAssertEqual(expandedLinkFromDir.count, 1)
        let expandedLinkDirect = try CueSheetEngine.expandToVirtualTracks(linkSheet, audioURL: symlinkWav)
        XCTAssertEqual(expandedLinkDirect.count, 1)
    }

    // MARK: - Archive Destination Containment & Expansion Bounds

    func testZipExtractorRejectsDotEntryAndSymlinkAncestors() throws {
        let root = try TestAudioFixtures.makeTempDirectory(prefix: "ZipContainment")
        defer { try? FileManager.default.removeItem(at: root) }

        let destRoot = root.appendingPathComponent("staging", isDirectory: true)
        let outsideDir = root.appendingPathComponent("outside", isDirectory: true)
        try FileManager.default.createDirectory(at: destRoot, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: outsideDir, withIntermediateDirectories: true)

        let symlinkDir = destRoot.appendingPathComponent("linked_sub", isDirectory: true)
        try FileManager.default.createSymbolicLink(at: symlinkDir, withDestinationURL: outsideDir)

        let destRootPath = destRoot.path.hasSuffix("/") ? destRoot.path : (destRoot.path + "/")

        // Root dot entries must be rejected
        XCTAssertThrowsError(try PureSwiftZipExtractor.validatedDestinationURL(
            relativePath: ".",
            destRoot: destRoot,
            destRootPath: destRootPath
        ))
        XCTAssertThrowsError(try PureSwiftZipExtractor.validatedDestinationURL(
            relativePath: "./",
            destRoot: destRoot,
            destRootPath: destRootPath
        ))

        // Paths traversing through an existing symlink ancestor outside destRoot must be rejected
        XCTAssertThrowsError(try PureSwiftZipExtractor.validatedDestinationURL(
            relativePath: "linked_sub/nested/track.flac",
            destRoot: destRoot,
            destRootPath: destRootPath
        ))

        let symlinkZip = try PureSwiftZipExtractor.createZip(entries: [
            ("linked_sub/nested/track.txt", Data("outside".utf8))
        ], compress: false)
        XCTAssertThrowsError(try PureSwiftZipExtractor.extract(
            archiveData: symlinkZip,
            archiveURL: root.appendingPathComponent("linked.zip"),
            to: destRoot
        ))
        XCTAssertFalse(FileManager.default.fileExists(atPath: outsideDir.appendingPathComponent("nested/track.txt").path))

        // Normal nested path inside destRoot succeeds
        let safeURL = try PureSwiftZipExtractor.validatedDestinationURL(
            relativePath: "Album/01 Track.flac",
            destRoot: destRoot,
            destRootPath: destRootPath
        )
        XCTAssertTrue(safeURL.path.hasSuffix("/Album/01 Track.flac"))
    }

    func testZipExpansionLimitRejectsSmallCompressedPayloadWithLargeExpansion() throws {
        // Under 1024 compressed bytes: floor is 64 KB, so 1 MB expansion must exceed the limit
        XCTAssertEqual(PureSwiftZipExtractor.maxSafeUncompressedBytes(forCompressedSize: 512), 64 * 1024)
        XCTAssertEqual(PureSwiftZipExtractor.maxSafeUncompressedBytes(forCompressedSize: 2048), 204_800)
        // Overflow-safe for huge sizes
        XCTAssertEqual(PureSwiftZipExtractor.maxSafeUncompressedBytes(forCompressedSize: UInt64.max), UInt64.max)

        let root = try TestAudioFixtures.makeTempDirectory(prefix: "ZipExpansion")
        defer { try? FileManager.default.removeItem(at: root) }
        let destDir = root.appendingPathComponent("out", isDirectory: true)

        // 256 KB of zeroes compresses well under 1024 bytes with DEFLATE and exceeds 64 KB limit
        let zeroes = Data(count: 256 * 1024)
        let archive = try PureSwiftZipExtractor.createZip(entries: [("zeros.bin", zeroes)], compress: true)
        XCTAssertLessThan(archive.count, 1024)
        XCTAssertThrowsError(try PureSwiftZipExtractor.extract(
            archiveData: archive,
            archiveURL: root.appendingPathComponent("zeros.zip"),
            to: destDir
        ))
    }

    // MARK: - FileOrganizer Path Component Sanitization

    func testSanitizePathComponentHandlesReservedStemsAndTruncationEdgeCases() {
        // Windows reserved names with extensions or suffixes after a dot
        XCTAssertEqual(FileOrganizer.sanitizePathComponent("CON.1", fat32Safe: true), "_CON.1")
        XCTAssertEqual(FileOrganizer.sanitizePathComponent("NUL.flac", fat32Safe: true), "_NUL.flac")
        XCTAssertEqual(FileOrganizer.sanitizePathComponent("aux.tar.gz", fat32Safe: true), "_aux.tar.gz")
        XCTAssertEqual(FileOrganizer.sanitizePathComponent("com1.wav", fat32Safe: true), "_com1.wav")
        XCTAssertEqual(FileOrganizer.sanitizePathComponent("CONCERT.flac", fat32Safe: true), "CONCERT.flac")

        // Trailing dot exposed by 230-byte UTF-8 truncation is trimmed when fat32Safe is enabled
        let trailingDotAfterTruncation = String(repeating: "a", count: 229) + ".suffix"
        let sanitized = FileOrganizer.sanitizePathComponent(trailingDotAfterTruncation, fat32Safe: true)
        XCTAssertLessThanOrEqual(sanitized.utf8.count, 230)
        XCTAssertFalse(sanitized.hasSuffix("."))
        XCTAssertEqual(sanitized, String(repeating: "a", count: 229))

        // Post-truncation result never becomes empty, ".", or ".."
        let dotsWithLongTail = ".." + String(repeating: " ", count: 250)
        let sanitizedDots = FileOrganizer.sanitizePathComponent(dotsWithLongTail, fat32Safe: false)
        XCTAssertEqual(sanitizedDots, "Unknown")
    }

    // MARK: - LRC Sidecar Read-Only Policy

    func testSaveSidecarLRCRespectsReadOnlyPolicy() throws {
        let root = try TestAudioFixtures.makeTempDirectory(prefix: "LRCReadOnlyPolicy")
        defer { try? FileManager.default.removeItem(at: root) }

        let audioURL = root.appendingPathComponent("song.flac")
        let sidecarURL = LRCBuilderEngine.sidecarLRCURL(forAudioURL: audioURL)
        let lines = [LRCSyncLine(text: "Opening line", timestampSeconds: 1.25)]

        XCTAssertThrowsError(
            try LRCBuilderEngine.saveSidecarLRC(
                lines: lines,
                forAudioURL: audioURL,
                title: "Song",
                policy: .neverModifyFiles
            )
        ) { error in
            guard case SonoKeepError.readOnlyPolicyViolation = error else {
                XCTFail("Expected readOnlyPolicyViolation, got \(error)")
                return
            }
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: sidecarURL.path))

        let written = try LRCBuilderEngine.saveSidecarLRC(
            lines: lines,
            forAudioURL: audioURL,
            title: "Song",
            policy: .canWriteTags
        )
        XCTAssertEqual(written.path, sidecarURL.path)
        XCTAssertTrue(FileManager.default.fileExists(atPath: sidecarURL.path))
    }

    // MARK: - AudioIntegrityBatchReport CSV Escaping

    func testAudioIntegrityBatchReportCSVEscaping() {
        let result = AudioIntegrityResult(
            trackID: UUID(),
            filePath: "/Music/=Album/track.flac",
            title: "=Track\rTitle",
            formatLabel: "FLAC",
            status: .warning,
            decodedFrames: 0,
            decodedDurationSeconds: 1.5,
            expectedDurationSeconds: 2.0,
            detail: "@note, \"check\"\rline2"
        )
        let report = AudioIntegrityBatchReport(results: [result])
        let csv = report.exportCSV()

        XCTAssertTrue(csv.contains("\"\t=Track\rTitle\""), csv)
        XCTAssertTrue(csv.contains("\"\t@note, \"\"check\"\"\rline2\""), csv)
        XCTAssertTrue(csv.contains(",1.50,2.00,"), csv)
    }
}

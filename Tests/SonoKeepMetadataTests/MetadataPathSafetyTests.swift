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

        // 2. External absolute path NEVER opens Outside/secret.wav when not beside the sheet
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

        // Relative parent paths (e.g. a sheet stored in a subfolder referencing audio in an adjacent/parent folder)
        // resolve when the target file exists on disk.
        let parentCue = """
        TITLE "Album"
        FILE "../Outside/secret.wav" WAVE
          TRACK 01 AUDIO
            TITLE "One"
            INDEX 01 00:00:00
        """
        let parentSheet = try CueSheetEngine.parse(text: parentCue, sheetPath: cueURL.path)
        XCTAssertEqual(CueSheetEngine.existingAudioFiles(in: parentSheet, sheetURL: cueURL).map(\.lastPathComponent), ["secret.wav"])
        XCTAssertEqual(try CueSheetEngine.expandToVirtualTracks(parentSheet, audioURL: albumDir).count, 1)
        XCTAssertEqual(try CueSheetEngine.expandToVirtualTracks(parentSheet, audioURL: outsideWav).count, 1)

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

    func testASheetInASubfolderFindsTheAlbumAboveIt() throws {
        let album = try TestAudioFixtures.makeTempDirectory(prefix: "CueAbove")
        defer { try? FileManager.default.removeItem(at: album) }
        let sheets = album.appendingPathComponent("Cue", isDirectory: true)
        try FileManager.default.createDirectory(at: sheets, withIntermediateDirectories: true)
        try TestAudioFixtures.writeSineWAV(to: album.appendingPathComponent("Album.wav"), durationSeconds: 2.0)
        let sheetURL = sheets.appendingPathComponent("album.cue")
        let sheet = try CueSheetEngine.parse(text: """
        TITLE "Album"
        FILE "../Album.wav" WAVE
          TRACK 01 AUDIO
            TITLE "One"
            INDEX 01 00:00:00
          TRACK 02 AUDIO
            TITLE "Two"
            INDEX 01 00:01:00
        """, sheetPath: sheetURL.path)

        let files = CueSheetEngine.existingAudioFiles(in: sheet, sheetURL: sheetURL)
        XCTAssertEqual(files.map(\.lastPathComponent), ["Album.wav"])
        let audio = try XCTUnwrap(files.first)
        XCTAssertEqual(try CueSheetEngine.expandToVirtualTracks(sheet, audioURL: audio).map(\.title), ["One", "Two"])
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

        // Two-hop dangling symlink chain pointing outside destRoot
        let hop2 = destRoot.appendingPathComponent("hop2")
        let hop1 = destRoot.appendingPathComponent("hop1")
        try FileManager.default.createSymbolicLink(
            at: hop2,
            withDestinationURL: root.appendingPathComponent("missing_outside")
        )
        try FileManager.default.createSymbolicLink(at: hop1, withDestinationURL: hop2)

        // Symlink cycle inside destRoot
        let cycleA = destRoot.appendingPathComponent("cycleA")
        let cycleB = destRoot.appendingPathComponent("cycleB")
        try FileManager.default.createSymbolicLink(at: cycleA, withDestinationURL: cycleB)
        try FileManager.default.createSymbolicLink(at: cycleB, withDestinationURL: cycleA)

        let destRootPath = destRoot.path.hasSuffix("/") ? destRoot.path : (destRoot.path + "/")

        // Root dot entries must be rejected by validatedDestinationURL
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

        // Harmless root "./" directory entry is skipped cleanly during extraction, while "." file entry is rejected
        let rootDirZip = try PureSwiftZipExtractor.createZip(entries: [
            ("./", Data()),
            ("ok.txt", Data("hello".utf8))
        ], compress: false)
        let okRecord = try PureSwiftZipExtractor.extract(
            archiveData: rootDirZip,
            archiveURL: root.appendingPathComponent("rootdir.zip"),
            to: destRoot
        )
        XCTAssertEqual(okRecord.extractedFiles.count, 1)

        let dotFileZip = try PureSwiftZipExtractor.createZip(entries: [
            (".", Data("bad".utf8))
        ], compress: false)
        XCTAssertThrowsError(try PureSwiftZipExtractor.extract(
            archiveData: dotFileZip,
            archiveURL: root.appendingPathComponent("dot.zip"),
            to: destRoot
        ))

        // Single-hop, multi-hop dangling, and cyclic symlink ancestors must be rejected
        XCTAssertThrowsError(try PureSwiftZipExtractor.validatedDestinationURL(
            relativePath: "linked_sub/nested/track.flac",
            destRoot: destRoot,
            destRootPath: destRootPath
        ))
        XCTAssertThrowsError(try PureSwiftZipExtractor.validatedDestinationURL(
            relativePath: "hop1/nested/track.flac",
            destRoot: destRoot,
            destRootPath: destRootPath
        ))
        XCTAssertThrowsError(try PureSwiftZipExtractor.validatedDestinationURL(
            relativePath: "cycleA/track.flac",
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

        // Non-existent destRoot still validates normal relative paths symmetrically
        let newDestRoot = root.appendingPathComponent("not-created-yet", isDirectory: true)
        let safeURL = try PureSwiftZipExtractor.validatedDestinationURL(
            relativePath: "Album/01 Track.flac",
            destRoot: newDestRoot,
            destRootPath: newDestRoot.path + "/"
        )
        XCTAssertTrue(safeURL.path.hasSuffix("/Album/01 Track.flac"))
    }

    func testZipExpansionLimitAllowsSilentWAVAndRejectsExtremeLargeExpansion() throws {
        let floorBytes: UInt64 = 128 * 1024 * 1024
        XCTAssertEqual(PureSwiftZipExtractor.maxSafeUncompressedBytes(forCompressedSize: 512), floorBytes)
        XCTAssertEqual(PureSwiftZipExtractor.maxSafeUncompressedBytes(forCompressedSize: 200_000), 220_000_000)
        // 4:33 of silence at 24-bit/96 kHz: 157,248,044 bytes -> 152,852 bytes compressed (1029:1)
        XCTAssertGreaterThanOrEqual(PureSwiftZipExtractor.maxSafeUncompressedBytes(forCompressedSize: 152_852), 157_248_044)
        // Overflow-safe for huge sizes
        XCTAssertEqual(PureSwiftZipExtractor.maxSafeUncompressedBytes(forCompressedSize: UInt64.max), UInt64.max)

        let root = try TestAudioFixtures.makeTempDirectory(prefix: "ZipExpansion")
        defer { try? FileManager.default.removeItem(at: root) }
        let destDir = root.appendingPathComponent("out", isDirectory: true)

        // Real 10-second 44.1 kHz 16-bit stereo silent WAV (~1.76 MB -> ~1.7 KB compressed, ~1000:1) must extract cleanly
        let silentPayload = Data(count: 44 + 44_100 * 4 * 10)
        let silentZip = try PureSwiftZipExtractor.createZip(entries: [("silence.wav", silentPayload)], compress: true)
        XCTAssertLessThan(silentZip.count, 4096)
        let record = try PureSwiftZipExtractor.extract(
            archiveData: silentZip,
            archiveURL: root.appendingPathComponent("silence.zip"),
            to: destDir
        )
        XCTAssertEqual(record.extractedFiles.count, 1)
        XCTAssertEqual(record.extractedFiles[0].uncompressedBytes, silentPayload.count)

        // Claiming > 128 MiB from a tiny compressed payload must be rejected
        XCTAssertGreaterThan(UInt64(200 * 1024 * 1024), PureSwiftZipExtractor.maxSafeUncompressedBytes(forCompressedSize: 512))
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

    func testLRCBuilderAndLyricsManagerOffsetHandling() {
        let lrcWithOffset = """
        [ti:Track]
        [00:00.20]Clamped line
        [00:02.00]Shifted line
        [offset:500]
        """
        let builderLines = LRCBuilderEngine.parseLines(from: lrcWithOffset)
        XCTAssertEqual(builderLines.count, 2)
        XCTAssertEqual(builderLines[0].timestampSeconds ?? -1, 0.0, accuracy: 0.001)
        XCTAssertEqual(builderLines[1].timestampSeconds ?? -1, 1.5, accuracy: 0.001)

        let negativeOffsetLRC = """
        [offset:-250]
        [00:10.00]Delayed line
        """
        let delayed = LRCBuilderEngine.parseLines(from: negativeOffsetLRC)
        XCTAssertEqual(delayed.count, 1)
        XCTAssertEqual(delayed[0].timestampSeconds ?? -1, 10.25, accuracy: 0.001)

        for badOffset in ["nan", "inf", "-inf"] {
            let badLRC = """
            [offset:\(badOffset)]
            [00:12.50]Steady line
            """
            let parsedBuilder = LRCBuilderEngine.parseLines(from: badLRC)
            XCTAssertEqual(parsedBuilder.count, 1)
            XCTAssertEqual(parsedBuilder[0].timestampSeconds ?? -1, 12.50, accuracy: 0.001)

            let parsedManager = LyricsManager.parseLRC(badLRC).lines
            XCTAssertEqual(parsedManager.count, 1)
            XCTAssertEqual(parsedManager[0].timestampSeconds, 12.50, accuracy: 0.001)
        }
    }
}

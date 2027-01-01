import Foundation
import XCTest
@testable import SonoKeepCore
@testable import SonoKeepMetadata

final class NewMusicInboxServiceTests: XCTestCase {

    // MARK: - Pure-Swift Sandbox-Safe ZIP Extractor Tests

    func testPureSwiftZipDeflateAndStoredRoundTripAndJunkFiltering() throws {
        let dir = try TestAudioFixtures.makeTempDirectory(prefix: "PureZipTests")
        defer { try? FileManager.default.removeItem(at: dir) }

        let repeatedPayload = Data(String(repeating: "SonoKeep lossless audio inbox test data! ", count: 500).utf8)
        let smallPayload = Data("hello world".utf8)

        let zipData = try PureSwiftZipExtractor.createZip(entries: [
            ("Artist - Album - 01 Opening.txt", repeatedPayload),
            ("notes/readme.txt", smallPayload),
            ("__MACOSX/._Artist - Album - 01 Opening.txt", Data([0x00, 0x05, 0x16, 0x07])),
            (".DS_Store", Data([0x00, 0x00, 0x00, 0x01]))
        ], compress: true)

        let zipURL = dir.appendingPathComponent("bandcamp.zip")
        try zipData.write(to: zipURL)

        let extractDir = dir.appendingPathComponent("extracted", isDirectory: true)
        let record = try PureSwiftZipExtractor.extract(archiveURL: zipURL, to: extractDir)

        XCTAssertEqual(record.extractedFiles.count, 2)
        XCTAssertEqual(record.skippedMacOSMetadataCount, 2)

        let extracted1 = try Data(contentsOf: extractDir.appendingPathComponent("Artist - Album - 01 Opening.txt"))
        XCTAssertEqual(extracted1, repeatedPayload)
        let extracted2 = try Data(contentsOf: extractDir.appendingPathComponent("notes/readme.txt"))
        XCTAssertEqual(extracted2, smallPayload)
    }

    func testPureSwiftZipRejectsZipSlipAndCRCCorruption() throws {
        let dir = try TestAudioFixtures.makeTempDirectory(prefix: "ZipSecurityTests")
        defer { try? FileManager.default.removeItem(at: dir) }

        // 1. Zip-Slip directory traversal
        let evilZipData = try PureSwiftZipExtractor.createZip(entries: [
            ("../../escaped.txt", Data("evil".utf8))
        ], compress: false)
        let evilZipURL = dir.appendingPathComponent("evil.zip")
        try evilZipData.write(to: evilZipURL)

        let extractDir = dir.appendingPathComponent("safe-staging", isDirectory: true)
        XCTAssertThrowsError(try PureSwiftZipExtractor.extract(archiveURL: evilZipURL, to: extractDir))
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir.appendingPathComponent("escaped.txt").path))

        // 2. CRC-32 corruption detection (flip a byte in stored payload)
        var corruptZip = try PureSwiftZipExtractor.createZip(entries: [
            ("track.bin", Data("0123456789ABCDEF".utf8))
        ], compress: false)
        // Stored payload starts right after 30 + "track.bin".count = 39 bytes
        corruptZip[39] ^= 0xFF
        let corruptURL = dir.appendingPathComponent("corrupt.zip")
        try corruptZip.write(to: corruptURL)

        XCTAssertThrowsError(try PureSwiftZipExtractor.extract(archiveURL: corruptURL, to: extractDir))
    }

    // MARK: - Bandcamp Filename Parser Tests

    func testBandcampFilenameCleanupVariants() {
        let p1 = NewMusicInboxService.parseBandcampFilename("Boards of Canada - Music Has the Right to Children - 01 Wildlife Analysis.flac")
        XCTAssertEqual(p1?.artist, "Boards of Canada")
        XCTAssertEqual(p1?.album, "Music Has the Right to Children")
        XCTAssertNil(p1?.discNumber)
        XCTAssertEqual(p1?.trackNumber, 1)
        XCTAssertEqual(p1?.title, "Wildlife Analysis")

        let p2 = NewMusicInboxService.parseBandcampFilename("Four Tet - Sixteen Oceans - 2-04 Baby.flac")
        XCTAssertEqual(p2?.artist, "Four Tet")
        XCTAssertEqual(p2?.album, "Sixteen Oceans")
        XCTAssertEqual(p2?.discNumber, 2)
        XCTAssertEqual(p2?.trackNumber, 4)
        XCTAssertEqual(p2?.title, "Baby")

        let p3 = NewMusicInboxService.parseBandcampFilename("Burial - Untrue - 03 - Archangel.wav")
        XCTAssertEqual(p3?.artist, "Burial")
        XCTAssertEqual(p3?.album, "Untrue")
        XCTAssertEqual(p3?.trackNumber, 3)
        XCTAssertEqual(p3?.title, "Archangel")
    }

    // MARK: - End-to-End Watch Folder Scan, Bandcamp ZIP Auto-Extract, Dry-Run Preview, Atomic Filing & Session Undo

    func testInboxScanBandcampZipAndXLDFoldersPreviewFileAndUndo() throws {
        let root = try TestAudioFixtures.makeTempDirectory(prefix: "NewMusicInboxE2E")
        defer { try? FileManager.default.removeItem(at: root) }

        let bandcampWatch = root.appendingPathComponent("Bandcamp Downloads", isDirectory: true)
        let xldWatch = root.appendingPathComponent("XLD Rips", isDirectory: true)
        let libraryRoot = root.appendingPathComponent("SonoKeep Library", isDirectory: true)
        let stagingDir = root.appendingPathComponent("Staging", isDirectory: true)
        try FileManager.default.createDirectory(at: bandcampWatch, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: xldWatch, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: libraryRoot, withIntermediateDirectories: true)

        // Create two real WAV audio fixtures to pack inside a Bandcamp .zip archive
        let tempAudioDir = root.appendingPathComponent("BuildFixtures", isDirectory: true)
        try FileManager.default.createDirectory(at: tempAudioDir, withIntermediateDirectories: true)

        let wav1URL = tempAudioDir.appendingPathComponent("t1.wav")
        let wav2URL = tempAudioDir.appendingPathComponent("t2.wav")
        try TestAudioFixtures.writeSineWAV(to: wav1URL, frequenciesHz: [440], durationSeconds: 0.25)
        try TestAudioFixtures.writeSineWAV(to: wav2URL, frequenciesHz: [523.25], durationSeconds: 0.25)
        let coverJPEG = try TestAudioFixtures.makeTestImage(width: 800, height: 800, format: .jpeg)

        let bandcampZipData = try PureSwiftZipExtractor.createZip(entries: [
            ("Boards of Canada - Geogaddi - 01 Ready Lets Go.wav", try Data(contentsOf: wav1URL)),
            ("Boards of Canada - Geogaddi - 02 Music Is Math.wav", try Data(contentsOf: wav2URL)),
            ("cover.jpg", coverJPEG)
        ], compress: true)
        let bandcampZipURL = bandcampWatch.appendingPathComponent("Boards of Canada - Geogaddi.zip")
        try bandcampZipData.write(to: bandcampZipURL)

        // Create an XLD rip album folder with a track numbering gap (tracks 1 and 3, missing 2) + XLD .log
        let xldAlbumDir = xldWatch.appendingPathComponent("Miles Davis - Sketches of Spain", isDirectory: true)
        try FileManager.default.createDirectory(at: xldAlbumDir, withIntermediateDirectories: true)
        try TestAudioFixtures.writeSineWAV(to: xldAlbumDir.appendingPathComponent("01 Concierto de Aranjuez.wav"), durationSeconds: 0.2)
        try TestAudioFixtures.writeSineWAV(to: xldAlbumDir.appendingPathComponent("03 Saeta.wav"), durationSeconds: 0.2)
        try Data("X Lossless Decoder version 20240101\nAll tracks accurately ripped".utf8)
            .write(to: xldAlbumDir.appendingPathComponent("Sketches.log"))

        let service = NewMusicInboxService()
        let scanResult = try service.scan(
            watchFolders: [bandcampWatch, xldWatch],
            libraryRoot: libraryRoot,
            organizePattern: "%albumartist%/%album%/%track:02d% %title%",
            stagingDirectory: stagingDir
        )

        XCTAssertEqual(scanResult.extractedArchives.count, 1)
        XCTAssertEqual(scanResult.albumCount, 2)
        XCTAssertEqual(scanResult.totalTrackCount, 4)

        // Verify Bandcamp album group
        guard let bcGroup = scanResult.albumGroups.first(where: { $0.source == .bandcamp }) else {
            return XCTFail("Expected Bandcamp album group")
        }
        XCTAssertEqual(bcGroup.artist, "Boards of Canada")
        XCTAssertEqual(bcGroup.album, "Geogaddi")
        XCTAssertEqual(bcGroup.trackCount, 2)
        XCTAssertEqual(bcGroup.tracks[0].track.title, "Ready Lets Go")
        XCTAssertEqual(bcGroup.tracks[0].track.trackNumber, 1)
        XCTAssertEqual(bcGroup.tracks[1].track.title, "Music Is Math")
        XCTAssertEqual(bcGroup.tracks[1].track.trackNumber, 2)
        XCTAssertEqual(bcGroup.sidecarArtworkURLs.count, 1)
        XCTAssertTrue(bcGroup.issues.contains { $0.kind == .messyBandcampFilename })
        XCTAssertFalse(bcGroup.issues.contains { $0.kind == .missingArtwork })
        XCTAssertEqual(
            bcGroup.tracks[0].proposedDestinationURL.path,
            libraryRoot.appendingPathComponent("Boards of Canada/Geogaddi/01 Ready Lets Go.wav").path
        )

        // Verify XLD rip group + issue detection (numbering gap + missing artwork)
        guard let xldGroup = scanResult.albumGroups.first(where: { $0.source == .xldRip }) else {
            return XCTFail("Expected XLD rip album group")
        }
        XCTAssertEqual(xldGroup.artist, "Miles Davis")
        XCTAssertEqual(xldGroup.album, "Sketches of Spain")
        XCTAssertTrue(xldGroup.issues.contains { $0.kind == .numberingGap })
        XCTAssertTrue(xldGroup.issues.contains { $0.kind == .missingArtwork })
        XCTAssertEqual(xldGroup.bookletAndLogURLs.count, 1)

        // 1. Dry-run preview MUST NOT move any files
        let previews = service.previewFileIntoLibrary(
            groups: [bcGroup],
            libraryRoot: libraryRoot,
            organizePattern: "%albumartist%/%album%/%track:02d% %title%"
        )
        XCTAssertEqual(previews.count, 1)
        XCTAssertEqual(previews[0].organizePlan.count, 2)
        XCTAssertEqual(previews[0].sidecarMoves.count, 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: previews[0].organizePlan[0].destinationPath))

        // 2. Read-only mode MUST refuse filing
        XCTAssertThrowsError(
            try service.fileIntoLibrary(
                groups: [bcGroup],
                libraryRoot: libraryRoot,
                organizePattern: "%albumartist%/%album%/%track:02d% %title%",
                policy: .neverModifyFiles
            )
        )

        // 3. Approve & File into Library atomically
        let transactions = try service.fileIntoLibrary(
            groups: [bcGroup],
            libraryRoot: libraryRoot,
            organizePattern: "%albumartist%/%album%/%track:02d% %title%"
        )
        XCTAssertEqual(transactions.count, 1)
        XCTAssertEqual(service.undoStackCount, 1)

        let filedTrack1Path = libraryRoot.appendingPathComponent("Boards of Canada/Geogaddi/01 Ready Lets Go.wav").path
        let filedTrack2Path = libraryRoot.appendingPathComponent("Boards of Canada/Geogaddi/02 Music Is Math.wav").path
        let filedCoverPath = libraryRoot.appendingPathComponent("Boards of Canada/Geogaddi/cover.jpg").path

        XCTAssertTrue(FileManager.default.fileExists(atPath: filedTrack1Path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: filedTrack2Path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: filedCoverPath))
        XCTAssertEqual(transactions[0].filedTracks[0].filePath, filedTrack1Path)

        // 4. Session-level Undo restores every audio file & cover.jpg back to staging!
        let undone = try service.undoLastFiling()
        XCTAssertEqual(undone.count, 1)
        XCTAssertTrue(undone[0].isUndone)
        XCTAssertEqual(service.undoStackCount, 0)

        XCTAssertFalse(FileManager.default.fileExists(atPath: filedTrack1Path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: filedCoverPath))
        XCTAssertTrue(FileManager.default.fileExists(atPath: bcGroup.tracks[0].sourceURL.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: bcGroup.tracks[1].sourceURL.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: bcGroup.sidecarArtworkURLs[0].path))
    }

    func testAtomicFileIntoLibraryRollsBackOnFailure() throws {
        let root = try TestAudioFixtures.makeTempDirectory(prefix: "InboxRollbackTests")
        defer { try? FileManager.default.removeItem(at: root) }

        let srcDir = root.appendingPathComponent("Source", isDirectory: true)
        let libDir = root.appendingPathComponent("Library", isDirectory: true)
        try FileManager.default.createDirectory(at: srcDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: libDir, withIntermediateDirectories: true)

        let existingFile = srcDir.appendingPathComponent("01 Real.wav")
        try TestAudioFixtures.writeSineWAV(to: existingFile, durationSeconds: 0.1)
        let missingFile = srcDir.appendingPathComponent("02 Missing.wav") // intentionally does NOT exist

        let t1 = Track(filePath: existingFile.path, title: "Real", artists: ["Tester"], album: "Atomic", albumArtists: ["Tester"], trackNumber: 1)
        let t2 = Track(filePath: missingFile.path, title: "Missing", artists: ["Tester"], album: "Atomic", albumArtists: ["Tester"], trackNumber: 2)

        let group = InboxAlbumGroup(
            artist: "Tester",
            album: "Atomic",
            sourceDirectory: srcDir,
            tracks: [
                InboxTrackItem(track: t1, sourceURL: existingFile, proposedDestinationURL: libDir.appendingPathComponent("Tester/Atomic/01 Real.wav")),
                InboxTrackItem(track: t2, sourceURL: missingFile, proposedDestinationURL: libDir.appendingPathComponent("Tester/Atomic/02 Missing.wav"))
            ]
        )

        let service = NewMusicInboxService()
        XCTAssertThrowsError(
            try service.fileIntoLibrary(
                groups: [group],
                libraryRoot: libDir,
                organizePattern: "%albumartist%/%album%/%track:02d% %title%"
            )
        )

        // First track MUST have been rolled back to its original source path!
        XCTAssertTrue(FileManager.default.fileExists(atPath: existingFile.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: libDir.appendingPathComponent("Tester/Atomic/01 Real.wav").path))
        XCTAssertEqual(service.undoStackCount, 0)
    }

    func testOnlyAFolderNamedEACMakesARip() throws {
        let root = try TestAudioFixtures.makeTempDirectory(prefix: "InboxRipNames")
        defer { try? FileManager.default.removeItem(at: root) }
        for (name, source) in [
            ("Qobuz/The Beach Boys - Peace", InboxDownloadSource.qobuz),
            ("Bandcamp/Teacher - Reaction", .bandcamp),
            ("EAC Rips/Bill Evans - Waltz for Debby", .xldRip)
        ] {
            let folder = root.appendingPathComponent(name, isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try TestAudioFixtures.writeSineWAV(to: folder.appendingPathComponent("01 Song.wav"), durationSeconds: 0.1)
            let scan = try NewMusicInboxService().scan(
                watchFolders: [folder.deletingLastPathComponent()],
                libraryRoot: root.appendingPathComponent("Library", isDirectory: true),
                organizePattern: "%albumartist%/%album%/%track:02d% %title%",
                existingLibraryTracks: []
            )
            XCTAssertEqual(scan.albumGroups.map(\.source), [source], name)
        }
    }

    func testQobuzWatchFolderDuplicateDetectionAndUndoByTransactionID() throws {
        let root = try TestAudioFixtures.makeTempDirectory(prefix: "InboxQobuzDupTests")
        defer { try? FileManager.default.removeItem(at: root) }

        let qobuzWatch = root.appendingPathComponent("Qobuz Downloads", isDirectory: true)
        let albumDir = qobuzWatch.appendingPathComponent("Bill Evans - Waltz for Debby", isDirectory: true)
        let libDir = root.appendingPathComponent("Library", isDirectory: true)
        try FileManager.default.createDirectory(at: albumDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: libDir, withIntermediateDirectories: true)

        let trackURL = albumDir.appendingPathComponent("01 My Foolish Heart.wav")
        try TestAudioFixtures.writeSineWAV(to: trackURL, durationSeconds: 0.15)
        let lowResCover = try TestAudioFixtures.makeTestImage(width: 250, height: 250, format: .jpeg)
        try lowResCover.write(to: albumDir.appendingPathComponent("cover.jpg"))
        try Data("%PDF-1.4\n".utf8).write(to: albumDir.appendingPathComponent("booklet.pdf"))

        let existingLibTrack = Track(
            filePath: libDir.appendingPathComponent("Bill Evans/Waltz for Debby/01 My Foolish Heart.flac").path,
            title: "My Foolish Heart",
            artists: ["Bill Evans"],
            album: "Waltz for Debby",
            albumArtists: ["Bill Evans"]
        )

        let service = NewMusicInboxService()
        let scan = try service.scan(
            watchFolders: [qobuzWatch],
            libraryRoot: libDir,
            organizePattern: "%albumartist%/%album%/%track:02d% %title%",
            existingLibraryTracks: [existingLibTrack]
        )

        XCTAssertEqual(scan.albumCount, 1)
        let group = scan.albumGroups[0]
        XCTAssertEqual(group.source, .qobuz)
        XCTAssertTrue(group.issues.contains { $0.kind == .duplicateInLibrary })
        XCTAssertTrue(group.issues.contains { $0.kind == .lowResArtwork })
        XCTAssertEqual(group.bookletAndLogURLs.count, 1)

        let txs = try service.fileIntoLibrary(
            groups: [group],
            libraryRoot: libDir,
            organizePattern: "%albumartist%/%album%/%track:02d% %title%"
        )
        XCTAssertEqual(txs.count, 1)
        XCTAssertTrue(FileManager.default.fileExists(atPath: libDir.appendingPathComponent("Bill Evans/Waltz for Debby/booklet.pdf").path))

        let undoneTx = try service.undoTransaction(id: txs[0].id)
        XCTAssertTrue(undoneTx.isUndone)
        XCTAssertTrue(FileManager.default.fileExists(atPath: trackURL.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: albumDir.appendingPathComponent("booklet.pdf").path))
        XCTAssertEqual(service.undoStackCount, 0)
    }

    func testUndoLastFilingFailsAndPreservesUndoRecordWhenDestinationDriveIsUnavailable() throws {
        let fm = FileManager.default
        let root = try TestAudioFixtures.makeTempDirectory(prefix: "InboxDriveGoneTests")
        defer { try? fm.removeItem(at: root) }

        let inboxDir = root.appendingPathComponent("Inbox/Album", isDirectory: true)
        let driveMount = root.appendingPathComponent("ExternalDrive", isDirectory: true)
        let disconnectedHolding = root.appendingPathComponent("DisconnectedDrive", isDirectory: true)
        let journalURL = root.appendingPathComponent("inbox-journal.json")
        try fm.createDirectory(at: inboxDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: driveMount, withIntermediateDirectories: true)

        let song1 = inboxDir.appendingPathComponent("01 Track One.wav")
        let song2 = inboxDir.appendingPathComponent("02 Track Two.wav")
        let cover = inboxDir.appendingPathComponent("cover.jpg")
        try TestAudioFixtures.writeSineWAV(to: song1, durationSeconds: 0.1)
        try TestAudioFixtures.writeSineWAV(to: song2, durationSeconds: 0.1)
        try Data("jpg".utf8).write(to: cover)

        let t1 = Track(filePath: song1.path, format: .wav, title: "Track One", artists: ["Artist"], album: "Album", albumArtists: ["Artist"], trackNumber: 1)
        let t2 = Track(filePath: song2.path, format: .wav, title: "Track Two", artists: ["Artist"], album: "Album", albumArtists: ["Artist"], trackNumber: 2)
        let group = InboxAlbumGroup(
            artist: "Artist",
            album: "Album",
            sourceDirectory: inboxDir,
            tracks: [
                InboxTrackItem(track: t1, sourceURL: song1, proposedDestinationURL: song1),
                InboxTrackItem(track: t2, sourceURL: song2, proposedDestinationURL: song2)
            ],
            sidecarArtworkURLs: [cover]
        )

        let service = NewMusicInboxService(journalURL: journalURL)
        let filed = try service.fileIntoLibrary(
            groups: [group],
            libraryRoot: driveMount,
            organizePattern: "%albumartist%/%album%/%track:02d% %title%",
            library: "main"
        )
        XCTAssertEqual(filed.count, 1)
        XCTAssertEqual(service.undoStackCount, 1)
        XCTAssertFalse(fm.fileExists(atPath: song1.path))

        // Simulate external drive disappearing before Undo.
        try fm.moveItem(at: driveMount, to: disconnectedHolding)

        XCTAssertThrowsError(try service.undoLastFiling(library: "main"))
        XCTAssertEqual(service.undoStackCount, 1)
        XCTAssertNotNil(service.lastFiling(inLibrary: "main"))
        XCTAssertFalse(service.sessionTransactions[0].isUndone)

        // Persisted journal must also retain the un-undone record across relaunch.
        let reloaded = NewMusicInboxService(journalURL: journalURL)
        XCTAssertEqual(reloaded.undoStackCount, 1)
        XCTAssertNotNil(reloaded.lastFiling(inLibrary: "main"))

        // Reconnect external drive: Undo must now restore every track and sidecar back to Inbox.
        try fm.moveItem(at: disconnectedHolding, to: driveMount)
        let undone = try reloaded.undoLastFiling(library: "main")
        XCTAssertEqual(undone.count, 1)
        XCTAssertEqual(undone.first?.isUndone, true)
        XCTAssertEqual(reloaded.undoStackCount, 0)
        XCTAssertTrue(fm.fileExists(atPath: song1.path))
        XCTAssertTrue(fm.fileExists(atPath: song2.path))
        XCTAssertTrue(fm.fileExists(atPath: cover.path))
    }

    /// Version 1.0 knew one library and did not name it, so after the update an album filed with it could not be taken back.
    func testAnAlbumFiledWithVersion1CanStillBeTakenBack() throws {
        let fm = FileManager.default
        let root = try TestAudioFixtures.makeTempDirectory(prefix: "InboxVersion1Tests")
        defer { try? fm.removeItem(at: root) }
        let inboxDir = root.appendingPathComponent("Inbox/Album", isDirectory: true)
        let music = root.appendingPathComponent("Music", isDirectory: true)
        // The app keeps the journal in the folder of its main library and asks with the path of the open library's folder.
        let mainLibrary = root.appendingPathComponent("SonoKeep", isDirectory: true)
        let journalURL = mainLibrary.appendingPathComponent("inbox-filing-journal.json")
        for folder in [inboxDir, music, mainLibrary] { try fm.createDirectory(at: folder, withIntermediateDirectories: true) }
        let song = inboxDir.appendingPathComponent("01 Track One.wav")
        try TestAudioFixtures.writeSineWAV(to: song, durationSeconds: 0.1)
        let track = Track(filePath: song.path, format: .wav, title: "Track One", artists: ["Artist"], album: "Album", albumArtists: ["Artist"], trackNumber: 1)
        let group = InboxAlbumGroup(
            artist: "Artist", album: "Album", sourceDirectory: inboxDir,
            tracks: [InboxTrackItem(track: track, sourceURL: song, proposedDestinationURL: song)]
        )
        _ = try NewMusicInboxService(journalURL: journalURL).fileIntoLibrary(groups: [group], libraryRoot: music)
        XCTAssertFalse(fm.fileExists(atPath: song.path))

        // As version 1.0 wrote it.
        var journal = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: journalURL)) as? [String: Any])
        for key in ["library", "destinationRoot"] {
            let batches = try XCTUnwrap(journal["batches"] as? [[[String: Any]]])
            journal["batches"] = batches.map { $0.map { filing in filing.filter { $0.key != key } } }
            let all = try XCTUnwrap(journal["allTransactions"] as? [[String: Any]])
            journal["allTransactions"] = all.map { filing in filing.filter { $0.key != key } }
        }
        try JSONSerialization.data(withJSONObject: journal).write(to: journalURL)

        let updated = NewMusicInboxService(journalURL: journalURL)
        let library = mainLibrary.standardizedFileURL.path
        XCTAssertNil(updated.lastFiling(inLibrary: root.appendingPathComponent("Other").path), "another library has nothing to take back")
        XCTAssertNotNil(updated.lastFiling(inLibrary: library))
        let undone = try updated.undoLastFiling(library: library)
        XCTAssertEqual(undone.flatMap(\.filedTracks).map(\.id), [track.id])
        XCTAssertTrue(fm.fileExists(atPath: song.path))
        XCTAssertNil(NewMusicInboxService(journalURL: journalURL).lastFiling(inLibrary: library))
    }

    func testUndoLastFilingDoesNotWedgeWhenSingleFiledSongWasDeletedOnOnlineLibrary() throws {
        let fm = FileManager.default
        let root = try TestAudioFixtures.makeTempDirectory(prefix: "InboxSingleDeletedTests")
        defer { try? fm.removeItem(at: root) }

        let inboxDir1 = root.appendingPathComponent("Inbox/AlbumOne", isDirectory: true)
        let inboxDir2 = root.appendingPathComponent("Inbox/AlbumTwo", isDirectory: true)
        let libDir = root.appendingPathComponent("Library", isDirectory: true)
        try fm.createDirectory(at: inboxDir1, withIntermediateDirectories: true)
        try fm.createDirectory(at: inboxDir2, withIntermediateDirectories: true)
        try fm.createDirectory(at: libDir, withIntermediateDirectories: true)

        let earlierSong = inboxDir1.appendingPathComponent("01 Earlier.wav")
        let song1 = inboxDir2.appendingPathComponent("01 Track One.wav")
        let song2 = inboxDir2.appendingPathComponent("02 Track Two.wav")
        try TestAudioFixtures.writeSineWAV(to: earlierSong, durationSeconds: 0.1)
        try TestAudioFixtures.writeSineWAV(to: song1, durationSeconds: 0.1)
        try TestAudioFixtures.writeSineWAV(to: song2, durationSeconds: 0.1)

        let earlierTrack = Track(filePath: earlierSong.path, format: .wav, title: "Earlier", artists: ["Artist A"], album: "Album One", albumArtists: ["Artist A"], trackNumber: 1)
        let t1 = Track(filePath: song1.path, format: .wav, title: "Track One", artists: ["Artist B"], album: "Album Two", albumArtists: ["Artist B"], trackNumber: 1)
        let t2 = Track(filePath: song2.path, format: .wav, title: "Track Two", artists: ["Artist B"], album: "Album Two", albumArtists: ["Artist B"], trackNumber: 2)

        let group1 = InboxAlbumGroup(
            artist: "Artist A",
            album: "Album One",
            sourceDirectory: inboxDir1,
            tracks: [InboxTrackItem(track: earlierTrack, sourceURL: earlierSong, proposedDestinationURL: earlierSong)]
        )
        let group2 = InboxAlbumGroup(
            artist: "Artist B",
            album: "Album Two",
            sourceDirectory: inboxDir2,
            tracks: [
                InboxTrackItem(track: t1, sourceURL: song1, proposedDestinationURL: song1),
                InboxTrackItem(track: t2, sourceURL: song2, proposedDestinationURL: song2)
            ]
        )

        let service = NewMusicInboxService()
        _ = try service.fileIntoLibrary(
            groups: [group1],
            libraryRoot: libDir,
            organizePattern: "%albumartist%/%album%/%track:02d% %title%"
        )
        let filed2 = try service.fileIntoLibrary(
            groups: [group2],
            libraryRoot: libDir,
            organizePattern: "%albumartist%/%album%/%track:02d% %title%"
        )
        XCTAssertEqual(service.undoStackCount, 2)

        // User permanently deletes one filed song while the library folder stays online.
        let dst1 = URL(fileURLWithPath: filed2[0].trackMoves[0].destinationPath)
        try fm.removeItem(at: dst1)

        // Undoing the second filing must restore song2, succeed, pop the batch, and allow undoing the earlier filing.
        let undone2 = try service.undoLastFiling()
        XCTAssertEqual(undone2.count, 1)
        XCTAssertEqual(undone2.first?.isUndone, true)
        XCTAssertTrue(fm.fileExists(atPath: song2.path))
        XCTAssertFalse(fm.fileExists(atPath: song1.path))
        XCTAssertEqual(service.undoStackCount, 1)

        let undone1 = try service.undoLastFiling()
        XCTAssertEqual(undone1.count, 1)
        XCTAssertEqual(service.undoStackCount, 0)
        XCTAssertTrue(fm.fileExists(atPath: earlierSong.path))
    }

    func testUndoLastFilingRestoresBesideExistingInboxFileWithoutOverwritingOrBlockingOlderFilings() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("InboxCollision_\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: root) }

        let olderDir = root.appendingPathComponent("Inbox/Older", isDirectory: true)
        let newerDir = root.appendingPathComponent("Inbox/Newer", isDirectory: true)
        let libDir = root.appendingPathComponent("Library", isDirectory: true)
        try fm.createDirectory(at: olderDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: newerDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: libDir, withIntermediateDirectories: true)

        let olderFile = olderDir.appendingPathComponent("song.wav")
        let newerFile = newerDir.appendingPathComponent("song.wav")
        try TestAudioFixtures.writeSineWAV(to: olderFile, durationSeconds: 0.1)
        try TestAudioFixtures.writeSineWAV(to: newerFile, durationSeconds: 0.1)
        let originalNewerBytes = try Data(contentsOf: newerFile)

        let olderTrack = Track(filePath: olderFile.path, format: .wav, title: "Song", artists: ["A"], album: "Older", albumArtists: ["A"])
        let newerTrack = Track(filePath: newerFile.path, format: .wav, title: "Song", artists: ["A"], album: "Newer", albumArtists: ["A"])
        let olderGroup = InboxAlbumGroup(
            artist: "A", album: "Older", sourceDirectory: olderDir,
            tracks: [InboxTrackItem(track: olderTrack, sourceURL: olderFile, proposedDestinationURL: olderFile)]
        )
        let newerGroup = InboxAlbumGroup(
            artist: "A", album: "Newer", sourceDirectory: newerDir,
            tracks: [InboxTrackItem(track: newerTrack, sourceURL: newerFile, proposedDestinationURL: newerFile)]
        )

        let service = NewMusicInboxService()
        _ = try service.fileIntoLibrary(groups: [olderGroup], libraryRoot: libDir, organizePattern: "%album%/%title%")
        _ = try service.fileIntoLibrary(groups: [newerGroup], libraryRoot: libDir, organizePattern: "%album%/%title%")
        XCTAssertEqual(service.undoStackCount, 2)

        // Same song arrives in Inbox again (plus an already-taken "(2)" copy).
        try fm.createDirectory(at: newerDir, withIntermediateDirectories: true)
        let secondDownload = Data("the second download".utf8)
        let existingCopy2 = Data("existing copy 2".utf8)
        try secondDownload.write(to: newerFile)
        let copy2File = newerDir.appendingPathComponent("song (2).wav")
        try existingCopy2.write(to: copy2File)

        // First undo restores newer beside colliding Inbox files and pops newer off the stack.
        let undoneNewer = try service.undoLastFiling()
        XCTAssertEqual(undoneNewer.count, 1)
        XCTAssertEqual(service.undoStackCount, 1)
        XCTAssertEqual(try Data(contentsOf: newerFile), secondDownload, "Existing Inbox file must not be overwritten")
        XCTAssertEqual(try Data(contentsOf: copy2File), existingCopy2, "Existing (2) file must not be overwritten")
        let copy3File = newerDir.appendingPathComponent("song (3).wav")
        XCTAssertTrue(fm.fileExists(atPath: copy3File.path), "Filed copy must restore beside colliding files")
        XCTAssertEqual(try Data(contentsOf: copy3File), originalNewerBytes)

        // Second undo reaches the older filing without being wedged.
        let undoneOlder = try service.undoLastFiling()
        XCTAssertEqual(undoneOlder.count, 1)
        XCTAssertEqual(service.undoStackCount, 0)
        XCTAssertTrue(fm.fileExists(atPath: olderFile.path))
    }

    func testMultiAlbumBatchPartialUndoReportsUndoneAlbumsAlongsideError() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("InboxPartial_\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: root) }

        let goesBackDir = root.appendingPathComponent("Inbox/GoesBack", isDirectory: true)
        let blockedDir = root.appendingPathComponent("Inbox/Blocked", isDirectory: true)
        let libDir = root.appendingPathComponent("Library", isDirectory: true)
        try fm.createDirectory(at: goesBackDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: blockedDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: libDir, withIntermediateDirectories: true)

        let goesBackFile = goesBackDir.appendingPathComponent("song.wav")
        let blockedFile = blockedDir.appendingPathComponent("song.wav")
        try TestAudioFixtures.writeSineWAV(to: goesBackFile, durationSeconds: 0.1)
        try TestAudioFixtures.writeSineWAV(to: blockedFile, durationSeconds: 0.1)

        let goesBackTrack = Track(filePath: goesBackFile.path, format: .wav, title: "Song", artists: ["A"], album: "Goes Back", albumArtists: ["A"])
        let blockedTrack = Track(filePath: blockedFile.path, format: .wav, title: "Song", artists: ["A"], album: "Blocked", albumArtists: ["A"])
        let goesBackGroup = InboxAlbumGroup(
            artist: "A", album: "Goes Back", sourceDirectory: goesBackDir,
            tracks: [InboxTrackItem(track: goesBackTrack, sourceURL: goesBackFile, proposedDestinationURL: goesBackFile)]
        )
        let blockedGroup = InboxAlbumGroup(
            artist: "A", album: "Blocked", sourceDirectory: blockedDir,
            tracks: [InboxTrackItem(track: blockedTrack, sourceURL: blockedFile, proposedDestinationURL: blockedFile)]
        )

        let service = NewMusicInboxService()
        let filed = try service.fileIntoLibrary(
            groups: [goesBackGroup, blockedGroup], libraryRoot: libDir, organizePattern: "%album%/%title%"
        )
        XCTAssertEqual(filed.count, 2)
        XCTAssertEqual(service.undoStackCount, 1)

        // Block restoration of Blocked by placing a regular file where its source directory used to be.
        if fm.fileExists(atPath: blockedDir.path) { try fm.removeItem(at: blockedDir) }
        try Data("blocker".utf8).write(to: blockedDir)

        var caughtError: Error?
        do {
            _ = try service.undoLastFiling()
            XCTFail("Expected partial undo error when one album cannot be restored")
        } catch {
            caughtError = error
        }

        XCTAssertTrue(fm.fileExists(atPath: goesBackFile.path), "Goes Back must be restored to Inbox")
        let partial = try XCTUnwrap(caughtError as? NewMusicInboxService.PartialUndoError, "Must wrap undone albums in PartialUndoError")
        XCTAssertEqual(partial.undoneTransactions.map(\.album), ["Goes Back"])
        XCTAssertEqual(partial.localizedDescription, partial.underlyingError.localizedDescription)
        XCTAssertEqual(service.undoStackCount, 1, "Blocked album must remain on undo stack")
    }

    func testUndoTransactionHandlesCollisionsMissingSongsAndVanishedDrive() throws {
        let fm = FileManager.default
        let root = try TestAudioFixtures.makeTempDirectory(prefix: "InboxUndoTxResilient")
        defer { try? fm.removeItem(at: root) }

        let inboxDir = root.appendingPathComponent("Inbox/Album", isDirectory: true)
        let driveMount = root.appendingPathComponent("ExternalDrive", isDirectory: true)
        let hiddenDrive = root.appendingPathComponent("HiddenDrive", isDirectory: true)
        try fm.createDirectory(at: inboxDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: driveMount, withIntermediateDirectories: true)

        let song1 = inboxDir.appendingPathComponent("01 First.wav")
        let song1Lrc = inboxDir.appendingPathComponent("01 First.lrc")
        let song2 = inboxDir.appendingPathComponent("02 Second.wav")
        try Data("orig-song-1".utf8).write(to: song1)
        try Data("orig-lrc-1".utf8).write(to: song1Lrc)
        try Data("orig-song-2".utf8).write(to: song2)

        let t1 = Track(filePath: song1.path, format: .wav, title: "First", artists: ["Art"], album: "Alb", albumArtists: ["Art"], trackNumber: 1)
        let t2 = Track(filePath: song2.path, format: .wav, title: "Second", artists: ["Art"], album: "Alb", albumArtists: ["Art"], trackNumber: 2)
        let group = InboxAlbumGroup(
            artist: "Art",
            album: "Alb",
            sourceDirectory: inboxDir,
            tracks: [
                InboxTrackItem(track: t1, sourceURL: song1, proposedDestinationURL: song1),
                InboxTrackItem(track: t2, sourceURL: song2, proposedDestinationURL: song2)
            ]
        )

        let service = NewMusicInboxService()
        let filed = try service.fileIntoLibrary(groups: [group], libraryRoot: driveMount, organizePattern: "%album%/%title%")
        let tx = try XCTUnwrap(filed.first)

        // 1. External drive vanishes -> undoTransaction must throw and keep tx on undo stack.
        try fm.moveItem(at: driveMount, to: hiddenDrive)
        XCTAssertThrowsError(try service.undoTransaction(id: tx.id))
        XCTAssertEqual(service.undoStackCount, 1)

        // 2. Drive returns, user deleted song2 from library, and a new download collides at song1's Inbox path!
        try fm.moveItem(at: hiddenDrive, to: driveMount)
        if let song2Move = tx.trackMoves.first(where: { $0.trackID == t2.id }) {
            try fm.removeItem(atPath: song2Move.destinationPath)
        }
        try Data("new-download".utf8).write(to: song1)

        let undone = try service.undoTransaction(id: tx.id)
        XCTAssertTrue(undone.isUndone)
        XCTAssertEqual(undone.restoredUnderOtherNames, true)
        XCTAssertEqual(service.undoStackCount, 0)
        // New download at song1 was NOT overwritten; original song1 + lyrics restored side-by-side as (2)!
        XCTAssertEqual(try Data(contentsOf: song1), Data("new-download".utf8))
        XCTAssertEqual(try Data(contentsOf: inboxDir.appendingPathComponent("01 First (2).wav")), Data("orig-song-1".utf8))
        XCTAssertEqual(try Data(contentsOf: inboxDir.appendingPathComponent("01 First (2).lrc")), Data("orig-lrc-1".utf8))
    }

    func testUndoRefusesToDropRecordWhenDriveVanishedAndNewFileArrivedAtInboxPath() throws {
        let fm = FileManager.default
        let root = try TestAudioFixtures.makeTempDirectory(prefix: "InboxUndoVanishedCollider")
        defer { try? fm.removeItem(at: root) }

        let inboxDir = root.appendingPathComponent("Inbox/Album", isDirectory: true)
        let driveMount = root.appendingPathComponent("ExternalDrive", isDirectory: true)
        let hiddenDrive = root.appendingPathComponent("HiddenDrive", isDirectory: true)
        try fm.createDirectory(at: inboxDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: driveMount, withIntermediateDirectories: true)

        let song = inboxDir.appendingPathComponent("01 Track.wav")
        try Data("filed-original".utf8).write(to: song)

        let track = Track(filePath: song.path, format: .wav, title: "Track", artists: ["Art"], album: "Alb", albumArtists: ["Art"], trackNumber: 1)
        let group = InboxAlbumGroup(
            artist: "Art",
            album: "Alb",
            sourceDirectory: inboxDir,
            tracks: [InboxTrackItem(track: track, sourceURL: song, proposedDestinationURL: song)]
        )

        let service = NewMusicInboxService()
        let filed = try service.fileIntoLibrary(groups: [group], libraryRoot: driveMount, organizePattern: "%album%/%title%")
        let tx = try XCTUnwrap(filed.first)

        // External library drive vanishes AND a brand-new download arrives at the original Inbox path.
        try fm.moveItem(at: driveMount, to: hiddenDrive)
        try Data("brand-new-download".utf8).write(to: song)

        // Undo MUST fail because the destination library drive is away, and MUST keep the undo record!
        XCTAssertThrowsError(try service.undoLastFiling())
        XCTAssertEqual(service.undoStackCount, 1)

        // Also verify undoTransaction(id:) refuses while the drive is away.
        XCTAssertThrowsError(try service.undoTransaction(id: tx.id))
        XCTAssertEqual(service.undoStackCount, 1)

        // Once the drive returns, Undo succeeds without overwriting the new download, restoring side-by-side!
        try fm.moveItem(at: hiddenDrive, to: driveMount)
        let undone = try service.undoLastFiling()
        XCTAssertEqual(undone.count, 1)
        XCTAssertEqual(service.undoStackCount, 0)
        XCTAssertEqual(try Data(contentsOf: song), Data("brand-new-download".utf8))
        XCTAssertEqual(try Data(contentsOf: inboxDir.appendingPathComponent("01 Track (2).wav")), Data("filed-original".utf8))
    }

    /// Songs without a folder of their own: when the last one leaves, the library folder is empty and goes too. A song that was
    /// back before must not count as one on a drive that is away then.
    func testUndoEndsWhenItTakesTheEmptyLibraryFolderAway() throws {
        let fm = FileManager.default
        for hasBooklet in [false, true] {
            let root = try TestAudioFixtures.makeTempDirectory(prefix: "InboxUndoFlat")
            defer { try? fm.removeItem(at: root) }
            let inbox = root.appendingPathComponent("Inbox/Album", isDirectory: true)
            let library = root.appendingPathComponent("Library", isDirectory: true)
            try fm.createDirectory(at: inbox, withIntermediateDirectories: true)
            try fm.createDirectory(at: library, withIntermediateDirectories: true)
            let songs = (hasBooklet ? ["a"] : ["a", "b", "c"]).map { inbox.appendingPathComponent("\($0).wav") }
            for song in songs { try Data(song.lastPathComponent.utf8).write(to: song) }
            let booklets = hasBooklet ? [inbox.appendingPathComponent("Booklet.pdf")] : []
            for file in booklets { try Data("pages".utf8).write(to: file) }
            let items = songs.map { song in
                InboxTrackItem(
                    track: Track(filePath: song.path, format: .wav, title: song.deletingPathExtension().lastPathComponent, artists: ["Art"], album: "Alb"),
                    sourceURL: song, proposedDestinationURL: song
                )
            }
            let service = NewMusicInboxService()
            let group = InboxAlbumGroup(artist: "Art", album: "Alb", sourceDirectory: inbox, tracks: items, bookletAndLogURLs: booklets)
            let filed = try XCTUnwrap(service.fileIntoLibrary(groups: [group], libraryRoot: library, organizePattern: "%title%").first)
            XCTAssertEqual(filed.sidecarMoves.isEmpty, !hasBooklet)

            // One song is put back by hand.
            try fm.createDirectory(at: inbox, withIntermediateDirectories: true)
            try fm.moveItem(atPath: filed.trackMoves[0].destinationPath, toPath: filed.trackMoves[0].sourcePath)

            XCTAssertEqual(try service.undoLastFiling().count, 1)
            XCTAssertEqual(service.undoStackCount, 0)
            XCTAssertFalse(fm.fileExists(atPath: library.path))
            for song in songs { XCTAssertEqual(try Data(contentsOf: song), Data(song.lastPathComponent.utf8)) }
        }
    }
}

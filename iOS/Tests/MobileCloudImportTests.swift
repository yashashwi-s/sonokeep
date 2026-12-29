import Combine
import SonoKeepCore
import XCTest
@testable import SonoKeep

/// Adding music: what is left behind when iOS ends the app, what is shown while waiting, and what is said at the end.
final class MobileCloudImportTests: XCTestCase {
    private var folder: URL!
    private var music: URL!
    private var database: LibraryDatabase!

    override func setUpWithError() throws {
        try super.setUpWithError()
        folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("SonoKeepCloudImport-\(UUID().uuidString)", isDirectory: true)
        music = folder.appendingPathComponent("Music", isDirectory: true)
        try FileManager.default.createDirectory(at: music, withIntermediateDirectories: true)
        database = try LibraryDatabase(inMemory: true)
    }

    override func tearDownWithError() throws {
        database?.closeSynchronously()
        try? FileManager.default.removeItem(at: folder)
        try super.tearDownWithError()
    }

    private var copies: UnsavedCopies {
        UnsavedCopies(directory: folder.appendingPathComponent("UnsavedCopies", isDirectory: true))
    }

    private func names(in directory: URL) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []).sorted()
    }

    @MainActor
    private func makeImporter() -> MobileImportManager {
        MobileImportManager(
            database: database,
            musicDirectoryURL: music,
            artworkCacheDirectoryURL: folder.appendingPathComponent("Artwork", isDirectory: true),
            shareInboxDirectoryURL: folder.appendingPathComponent("ShareInbox", isDirectory: true),
            linkedFoldersStore: LinkedFoldersStore(storageURL: folder.appendingPathComponent("linked-folders.json"))
        )
    }

    /// A short tone. Every `pitch` is another song.
    @discardableResult
    private func writeTone(_ name: String, pitch: Double, in directory: URL) throws -> URL {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent(name)
        let rate = 44_100
        var samples = Data()
        for frame in 0..<(rate / 4) {
            let value = sin(2.0 * Double.pi * pitch * Double(frame) / Double(rate)) * 12_000.0
            withUnsafeBytes(of: Int16(value).littleEndian) { samples.append(contentsOf: $0) }
        }
        var file = Data()
        func text(_ value: String) { file.append(contentsOf: Array(value.utf8)) }
        func number<T: FixedWidthInteger>(_ value: T) { withUnsafeBytes(of: value.littleEndian) { file.append(contentsOf: $0) } }
        text("RIFF"); number(UInt32(36 + samples.count)); text("WAVE")
        text("fmt "); number(UInt32(16)); number(UInt16(1)); number(UInt16(1))
        number(UInt32(rate)); number(UInt32(rate * 2)); number(UInt16(2)); number(UInt16(16))
        text("data"); number(UInt32(samples.count))
        file.append(samples)
        try file.write(to: url)
        return url
    }

    /// What an import leaves when iOS ends the app after the copy and before the save.
    private func leaveCopyBehind(_ name: String, pitch: Double) throws {
        try writeTone(name, pitch: pitch, in: music)
        copies.name(copies.begin(UUID()), name)
    }

    // MARK: - iOS ended the app during an import

    @MainActor
    func testSongsCopiedButNotSavedComeBackAtTheNextStartAndOnlyOnce() async throws {
        try leaveCopyBehind("Lost.wav", pitch: 440)
        // Its file could not be deleted when the user removed the song. No import left it, so it stays away.
        try writeTone("Removed.wav", pitch: 550, in: music)
        let half = UUID()
        _ = copies.begin(half)
        try Data("half".utf8).write(to: UnsavedCopies.temporaryCopy(half, in: music))

        let importer = makeImporter()
        await importer.addCopiesLeftBehind()

        let tracks = try await database.fetchAllTracks()
        XCTAssertEqual(tracks.map(\.title), ["Lost"])
        XCTAssertEqual(tracks.first?.filePath, music.appendingPathComponent("Lost.wav").path)
        XCTAssertEqual(tracks.first?.relativePath, "Lost.wav")
        XCTAssertEqual(importer.lastImportReport?.importedCount, 1)
        XCTAssertFalse(importer.isImporting)
        XCTAssertEqual(names(in: music), ["Lost.wav", "Removed.wav"], "The half copy is gone")
        XCTAssertEqual(names(in: copies.directory), [])

        let nextStart = makeImporter()
        await nextStart.addCopiesLeftBehind()
        let count = try await database.fetchTrackCount()
        XCTAssertEqual(count, 1)
        XCTAssertNil(nextStart.lastImportReport, "Nothing happened, so nothing is said")
    }

    @MainActor
    func testACopyLeftBehindIsNotAddedTwice() async throws {
        let importer = makeImporter()
        // The user added the same file again before the leftovers were looked at.
        let original = try writeTone("Again.wav", pitch: 440, in: folder.appendingPathComponent("Files"))
        await importer.importFileURLs([original], linkFolderIfPossible: false)
        try leaveCopyBehind("Again-2.wav", pitch: 440)
        // The song was saved, only its note was not removed any more.
        copies.name(copies.begin(UUID()), "Again.wav")

        await importer.addCopiesLeftBehind()
        let count = try await database.fetchTrackCount()
        XCTAssertEqual(count, 1)
        XCTAssertEqual(names(in: music), ["Again.wav"])
        XCTAssertEqual(names(in: copies.directory), [])
    }

    @MainActor
    func testTwoNotesForOneFileDoNotDeleteIt() async throws {
        try leaveCopyBehind("Once.wav", pitch: 440)
        copies.name(copies.begin(UUID()), "Once.wav")

        await makeImporter().addCopiesLeftBehind()
        let count = try await database.fetchTrackCount()
        XCTAssertEqual(count, 1)
        XCTAssertEqual(names(in: music), ["Once.wav"], "It is the only copy")
        XCTAssertEqual(names(in: copies.directory), [])
    }

    @MainActor
    func testACopyStaysWhenTheOtherFileHasOtherMusicByNow() async throws {
        let importer = makeImporter()
        let original = try writeTone("Kept.wav", pitch: 440, in: folder.appendingPathComponent("Files"))
        await importer.importFileURLs([original], linkFolderIfPossible: false)
        try writeTone("Kept.wav", pitch: 660, in: music)
        try leaveCopyBehind("Kept-2.wav", pitch: 440)

        await importer.addCopiesLeftBehind()
        XCTAssertEqual(names(in: music), ["Kept-2.wav", "Kept.wav"], "Nothing else has this music any more")
    }

    @MainActor
    func testACopyStaysWhenASongStillHasTheOldPathToIt() async throws {
        let importer = makeImporter()
        let original = try writeTone("Twin.wav", pitch: 440, in: folder.appendingPathComponent("Files"))
        await importer.importFileURLs([original], linkFolderIfPossible: false)
        try leaveCopyBehind("Twin-2.wav", pitch: 440)
        // Saved before an update of the app gave the Music folder another path.
        try await database.upsertTrack(Track(filePath: "/before-the-update/Music/Twin-2.wav", title: "Twin"))

        await importer.addCopiesLeftBehind()
        XCTAssertEqual(names(in: music), ["Twin-2.wav", "Twin.wav"])
    }

    private actor Notes {
        private(set) var names: [String] = []
        func set(_ names: [String]) { self.names = names }
    }

    @MainActor
    func testAnImportNotesItsCopiesUntilTheyAreSaved() async throws {
        let files = folder.appendingPathComponent("Files", isDirectory: true)
        let here = try writeTone("Here.wav", pitch: 440, in: files)
        try Data("stand-in".utf8).write(to: files.appendingPathComponent(".There.wav.icloud"))
        let importer = makeImporter()
        let noted = Notes()
        let copies = self.copies
        // This runs between the copy of the first song and the save at the end.
        importer.downloadFromCloud = { _ in
            let open = (try? FileManager.default.contentsOfDirectory(at: copies.directory, includingPropertiesForKeys: nil)) ?? []
            await noted.set(open.map { String(decoding: (try? Data(contentsOf: $0)) ?? Data(), as: UTF8.self) })
            return false
        }
        await importer.importFileURLs([here, files.appendingPathComponent("There.wav")], linkFolderIfPossible: false)
        let during = await noted.names
        XCTAssertEqual(during, ["Here.wav"])
        XCTAssertEqual(names(in: copies.directory), [])
        let count = try await database.fetchTrackCount()
        XCTAssertEqual(count, 1)
    }

    // MARK: - What is shown and said

    @MainActor
    func testAnEmptyOrDamagedFileSaysWhyItWasNotAdded() async throws {
        let empty = folder.appendingPathComponent("Empty.mp3")
        try Data().write(to: empty)
        let importer = makeImporter()
        await importer.importFileURLs([empty], linkFolderIfPossible: true)
        let report = try XCTUnwrap(importer.lastImportReport)
        XCTAssertEqual(report.failedItems.count, 1)
        XCTAssertTrue(report.needsExplanation)
        let reason = try XCTUnwrap(report.failedItems.first?.reason)
        XCTAssertFalse(reason.isEmpty)
        XCTAssertTrue(report.summaryText.contains(reason), report.summaryText)
    }

    @MainActor
    func testACopyProtectedSongSaysWhereItPlays() async throws {
        let files = folder.appendingPathComponent("Files", isDirectory: true)
        try writeTone("Bought.m4p", pitch: 440, in: files)
        let importer = makeImporter()
        await importer.importFileURLs([files], linkFolderIfPossible: true)
        XCTAssertEqual(importer.lastImportReport?.refusedCount, 1)
        XCTAssertEqual(importer.lastRefusalMessage, SupportedMobileFormats.protectedRefusalReason)
        let count = try await database.fetchTrackCount()
        XCTAssertEqual(count, 0)

        // Looking for new songs at the next start does not say it again, and keeps the page of the last import.
        let before = try XCTUnwrap(importer.latestReceipt)
        await importer.rescanLinkedFolders()
        XCTAssertEqual(importer.latestReceipt, before)
    }

    @MainActor
    func testFilesThatNeverWorkCanBeDeleted() async throws {
        let inbox = folder.appendingPathComponent("ShareInbox", isDirectory: true)
        try FileManager.default.createDirectory(at: inbox, withIntermediateDirectories: true)
        try Data("not music".utf8).write(to: inbox.appendingPathComponent("00000001__Broken.mp3"))
        let importer = makeImporter()
        await importer.ingestShareExtensionInbox()
        XCTAssertEqual(importer.retryableFileCount, 1)
        await importer.retryFailedImports()
        XCTAssertEqual(importer.retryableFileCount, 1)
        let asked = importer.failedFiles()
        // A second one fails while the question is open. Nobody was asked about that one.
        try Data("not music either".utf8).write(to: inbox.appendingPathComponent("00000002__Later.mp3"))
        await importer.ingestShareExtensionInbox()
        XCTAssertEqual(importer.retryableFileCount, 2)
        await importer.deleteFailedImports(asked)
        XCTAssertEqual(importer.retryableFileCount, 1)
        await importer.deleteFailedImports(importer.failedFiles())
        XCTAssertEqual(importer.retryableFileCount, 0)
        XCTAssertEqual(names(in: folder.appendingPathComponent("ImportRetry", isDirectory: true)), [])
    }

    @MainActor
    func testOnlyAnImportWithoutSurprisesNeedsNoExplanation() async throws {
        let importer = makeImporter()
        let song = try writeTone("Song.wav", pitch: 440, in: folder.appendingPathComponent("Files"))
        await importer.importFileURLs([song], linkFolderIfPossible: false)
        XCTAssertEqual(importer.lastImportReport?.needsExplanation, false)
        await importer.importFileURLs([song], linkFolderIfPossible: false)
        XCTAssertEqual(importer.lastImportReport?.duplicatesSkipped, 1)
        XCTAssertEqual(importer.lastImportReport?.needsExplanation, true, "The same song again adds nothing")
    }

    @MainActor
    func testSharedSongsCountUpAndTheRestWaitsAfterStop() async throws {
        let importer = makeImporter()
        let inbox = folder.appendingPathComponent("ShareInbox", isDirectory: true)
        for index in 1...3 { try writeTone("0000000\(index)__Song \(index).wav", pitch: 300 + Double(index) * 50, in: inbox) }
        var shown: [Double] = []
        let watcher = importer.$importFraction.sink { fraction in
            guard let fraction else { return }
            shown.append(fraction)
            // The second song has started. It is finished, the third one is not begun.
            if fraction > 0 { MainActor.assumeIsolated { importer.stopImport() } }
        }
        await importer.ingestShareExtensionInbox()
        watcher.cancel()

        XCTAssertEqual(shown.count, 2)
        XCTAssertEqual(shown.first ?? -1, 0, accuracy: 0.001)
        XCTAssertEqual(shown.last ?? -1, 1.0 / 3.0, accuracy: 0.001)
        XCTAssertEqual(importer.lastImportReport?.wasStopped, true)
        XCTAssertEqual(importer.lastImportReport?.importedCount, 2)
        XCTAssertEqual(importer.retryableFileCount, 1)
        XCTAssertEqual(names(in: inbox), [])
        XCTAssertNil(importer.importFraction)
        XCTAssertFalse(importer.isLongImport)

        await importer.retryFailedImports()
        let count = try await database.fetchTrackCount()
        XCTAssertEqual(count, 3)
        XCTAssertEqual(importer.retryableFileCount, 0)
    }

    @MainActor
    func testAddingTheSampleSongsCanBeStopped() async throws {
        let importer = makeImporter()
        let watcher = importer.$importFraction.sink { fraction in
            if let fraction, fraction > 0 { MainActor.assumeIsolated { importer.stopImport() } }
        }
        await importer.importSampleMusic()
        watcher.cancel()
        let count = try await database.fetchTrackCount()
        XCTAssertEqual(count, 0)
        XCTAssertFalse(importer.isImporting)
        XCTAssertFalse(importer.canStopImport)
        XCTAssertEqual(names(in: music.appendingPathComponent("ListeningRoom-v1", isDirectory: true)), [])

        await importer.importSampleMusic()
        let again = try await database.fetchTrackCount()
        XCTAssertEqual(again, 7)
    }
    /// iOS ends the app while the sample songs are copied: the files are there, no song in the library knows them.
    @MainActor
    func testSampleSongsOfAnInterruptedAttemptAreRemovedAndOtherFilesStay() async throws {
        let importer = makeImporter()
        await importer.importSampleMusic()
        let room = music.appendingPathComponent("ListeningRoom-v1", isDirectory: true)
        let inUse = names(in: room)
        XCTAssertEqual(inUse.count, 1)

        let interrupted = room.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let foreign = room.appendingPathComponent(UUID().uuidString, isDirectory: true)
        for directory in [interrupted, foreign] {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try Data("half".utf8).write(to: directory.appendingPathComponent("legacy.0.wav"))
        }
        try Data("mine".utf8).write(to: foreign.appendingPathComponent("notes.txt"))

        await importer.importSampleMusic()
        XCTAssertEqual(Set(names(in: room)), Set(inUse + [foreign.lastPathComponent]))
        let songs = try await database.fetchAllTracks()
        XCTAssertEqual(songs.count, 7)
        XCTAssertTrue(songs.allSatisfy { FileManager.default.fileExists(atPath: $0.filePath) })
    }
}

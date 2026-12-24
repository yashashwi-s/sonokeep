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
}

import SonoKeepCore
import SwiftUI
import XCTest
@testable import SonoKeep

/// Faults that a second reader found after the pages were done.
@MainActor
final class MobileSecondReaderLibraryTests: XCTestCase {
    private var folder: URL!
    private var database: LibraryDatabase!

    override func setUpWithError() throws {
        try super.setUpWithError()
        folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("SonoKeepSecondReader-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        database = try LibraryDatabase(inMemory: true)
    }

    override func tearDownWithError() throws {
        database?.closeSynchronously()
        try? FileManager.default.removeItem(at: folder)
        try super.tearDownWithError()
    }

    private func makeImporter() -> MobileImportManager {
        MobileImportManager(
            database: database,
            musicDirectoryURL: folder.appendingPathComponent("Music", isDirectory: true),
            artworkCacheDirectoryURL: folder.appendingPathComponent("Artwork", isDirectory: true),
            shareInboxDirectoryURL: folder.appendingPathComponent("ShareInbox", isDirectory: true),
            linkedFoldersStore: LinkedFoldersStore(storageURL: folder.appendingPathComponent("linked-folders.json"))
        )
    }

    /// A short tone. Every `pitch` is another song.
    private func writeTone(_ name: String, pitch: Double, in directory: URL) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let rate = 44_100
        var samples = Data()
        for frame in 0..<(rate / 4) {
            let value = sin(2.0 * Double.pi * pitch * Double(frame) / Double(rate)) * 12_000.0
            withUnsafeBytes(of: Int16(value).littleEndian) { samples.append(contentsOf: $0) }
        }
        var file = Data()
        func text(_ value: String) { file.append(contentsOf: Array(value.utf8)) }
        func number<T: FixedWidthInteger>(_ value: T) {
            withUnsafeBytes(of: value.littleEndian) { file.append(contentsOf: $0) }
        }
        text("RIFF"); number(UInt32(36 + samples.count)); text("WAVE")
        text("fmt "); number(UInt32(16)); number(UInt16(1)); number(UInt16(1))
        number(UInt32(rate)); number(UInt32(rate * 2)); number(UInt16(2)); number(UInt16(16))
        text("data"); number(UInt32(samples.count))
        file.append(samples)
        try file.write(to: directory.appendingPathComponent(name))
    }

    // MARK: - Linked folders

    /// A folder that can't be read is what the app sees of a drive that is away.
    private func setReadable(_ isReadable: Bool, _ directory: URL) throws {
        try FileManager.default.setAttributes(
            [.posixPermissions: isReadable ? 0o755 : 0o000], ofItemAtPath: directory.path
        )
    }

    /// The other folder is there, but the moved file in it can't be read just now.
    func testASongMovedToAFileThatCantBeReadKeepsEverything() async throws {
        let importer = makeImporter()
        let first = folder.appendingPathComponent("Drive", isDirectory: true)
        let second = folder.appendingPathComponent("Shelf", isDirectory: true)
        try writeTone("Moved.wav", pitch: 300, in: first)
        try writeTone("Stays.wav", pitch: 400, in: first)
        try writeTone("Other.wav", pitch: 500, in: second)
        await importer.importFileURLs([first, second], linkFolderIfPossible: true)
        let songs = try await database.fetchAllTracks()
        var song = try XCTUnwrap(songs.first { $0.filePath.hasSuffix("/Drive/Moved.wav") })
        song.rating = 80
        try await database.upsertTrack(song)

        let moved = second.appendingPathComponent("Moved.wav")
        try FileManager.default.moveItem(at: first.appendingPathComponent("Moved.wav"), to: moved)
        try setReadable(false, moved)
        defer { try? setReadable(true, moved) }
        await importer.rescanLinkedFolders()
        let missing = try await database.fetchTrack(id: song.id)
        XCTAssertEqual(missing?.rating, 80, "The file that can't be read may be this song")
        XCTAssertEqual(missing?.isOffline, true)
    }

    func testASongMovedToADriveThatIsAwayKeepsEverything() async throws {
        let importer = makeImporter()
        let first = folder.appendingPathComponent("Drive", isDirectory: true)
        let second = folder.appendingPathComponent("Shelf", isDirectory: true)
        try writeTone("Moved.wav", pitch: 300, in: first)
        try writeTone("Stays.wav", pitch: 400, in: first)
        try writeTone("Other.wav", pitch: 500, in: second)
        await importer.importFileURLs([first, second], linkFolderIfPossible: true)
        let songs = try await database.fetchAllTracks()
        XCTAssertEqual(songs.count, 3)
        var song = try XCTUnwrap(songs.first { $0.filePath.hasSuffix("/Drive/Moved.wav") })
        song.rating = 80
        try await database.upsertTrack(song)

        try FileManager.default.moveItem(
            at: first.appendingPathComponent("Moved.wav"), to: second.appendingPathComponent("Moved.wav")
        )
        try setReadable(false, second)
        defer { try? setReadable(true, second) }
        await importer.rescanLinkedFolders()
        let missing = try await database.fetchTrack(id: song.id)
        XCTAssertEqual(missing?.rating, 80, "The other drive may have it")
        XCTAssertEqual(missing?.isOffline, true)

        try setReadable(true, second)
        await importer.rescanLinkedFolders()
        let found = try await database.fetchTrack(id: song.id)
        XCTAssertEqual(found?.rating, 80)
        XCTAssertEqual(found?.isOffline, false)
        XCTAssertEqual(found?.filePath.hasSuffix("/Shelf/Moved.wav"), true)
    }

    func testTheListsHearOfADriveThatWentOrCameBack() async throws {
        let importer = makeImporter()
        let drive = folder.appendingPathComponent("Drive", isDirectory: true)
        try writeTone("Song.wav", pitch: 300, in: drive)
        await importer.importFileURLs([drive], linkFolderIfPossible: true)
        await importer.rescanLinkedFolders()

        var messages = 0
        let observer = NotificationCenter.default.addObserver(
            forName: .sonoKeepMobileLibraryDidChange, object: nil, queue: nil
        ) { _ in MainActor.assumeIsolated { messages += 1 } }
        defer { NotificationCenter.default.removeObserver(observer) }

        try setReadable(false, drive)
        defer { try? setReadable(true, drive) }
        await importer.rescanLinkedFolders()
        XCTAssertEqual(messages, 1, "The drive went")
        await importer.rescanLinkedFolders()
        XCTAssertEqual(messages, 1, "Nothing changed, so nothing is loaded again")
        try setReadable(true, drive)
        await importer.rescanLinkedFolders()
        XCTAssertEqual(messages, 2, "The drive is back")
        await importer.rescanLinkedFolders()
        XCTAssertEqual(messages, 2)
    }

    // MARK: - Sync

    func testANumberThatMeansAnotherChangeNowIsNoticed() throws {
        let song = UUID().uuidString
        let time = Date(timeIntervalSince1970: 1_798_000_000.25)
        let entry = ChangeLogEntry(seq: 900, entityType: .track, entityID: song, op: .upsert, updatedAt: time)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .millisecondsSince1970
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .millisecondsSince1970
        let known = try decoder.decode(MacChange.self, from: encoder.encode(MacChange(entry)))
        XCTAssertFalse(known.isContradicted(by: entry))

        var other = entry
        other.entityID = UUID().uuidString
        XCTAssertTrue(known.isContradicted(by: other))
        other = entry
        other.op = .delete
        XCTAssertTrue(known.isContradicted(by: other))
        other = entry
        other.updatedAt = time.addingTimeInterval(86_400)
        XCTAssertTrue(known.isContradicted(by: other), "The same song was changed again, on another day")
        // Another number proves nothing.
        other.seq = 901
        XCTAssertFalse(known.isContradicted(by: other))
    }

    // MARK: - Two windows on iPad

    func testClosingWiFiTransferInOneWindowKeepsItForTheOther() async throws {
        let importer = MobileImportManager(
            database: database,
            musicDirectoryURL: folder.appendingPathComponent("Music", isDirectory: true),
            artworkCacheDirectoryURL: folder.appendingPathComponent("Artwork", isDirectory: true),
            shareInboxDirectoryURL: folder.appendingPathComponent("ShareInbox", isDirectory: true),
            linkedFoldersStore: LinkedFoldersStore(storageURL: folder.appendingPathComponent("linked-folders.json")),
            preferredWiFiPort: 0
        )
        defer { importer.stopWiFiTransferServer() }
        let first = UUID()
        let second = UUID()
        importer.showWiFiTransfer(in: first)
        importer.showWiFiTransfer(in: second)
        await importer.startWiFiTransferServer()
        XCTAssertTrue(importer.isWiFiTransferRunning)
        importer.hideWiFiTransfer(in: first)
        XCTAssertTrue(importer.isWiFiTransferRunning, "The other window may be in the middle of an upload")
        importer.hideWiFiTransfer(in: first)
        XCTAssertTrue(importer.isWiFiTransferRunning)
        importer.hideWiFiTransfer(in: second)
        XCTAssertFalse(importer.isWiFiTransferRunning)
    }

    // MARK: - Words in the user's language

    func testNamesForMissingTagsAreTranslatedOnlyOnScreen() throws {
        XCTAssertEqual("Tess Arden".shownName, "Tess Arden")
        XCTAssertEqual("".shownName, "")
        let path = try XCTUnwrap(Bundle.main.path(forResource: "de", ofType: "lproj"))
        let german = try XCTUnwrap(Bundle(path: path))
        let words = [
            "Unknown Artist", "Unknown Album", "Unknown Composer", "Song Radio", "Artist Radio",
            "Seed song", "Seed artist", "Destination song", "Various Artists"
        ]
        for word in words {
            let translated = german.localizedString(forKey: word, value: nil, table: nil)
            XCTAssertNotEqual(translated, word)
        }
        // The keys that hearts, notes and links hang on stay the same in every language.
        let album = try XCTUnwrap(AlbumGrouper.group(tracks: [Track(filePath: "/a.flac", title: "Low Tide")]).first)
        XCTAssertEqual(album.title, "Unknown Album")
        XCTAssertEqual(album.albumArtist, "Unknown Artist")
    }
}

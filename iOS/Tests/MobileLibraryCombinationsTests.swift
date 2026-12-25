import BackgroundTasks
import Network
import SonoKeepCore
import SonoKeepSync
import XCTest
@testable import SonoKeep

/// iOS refuses to plan a task in a test, because the app registers them only when it is really launched.
private final class SilentTaskSubmitter: MobileBGTaskSubmitting {
    func submit(_ request: BGTaskRequest) async throws {}
    func cancel(identifier: String) {}
}

/// The file in which the sync remembers its state, as far as these tests fill it.
private struct SavedSyncState: Encodable {
    var localPeerID = "iphone-combinations"
    var autoSyncEnabled = false
    var peerMetadata: [String: String] = [:]
    var pendingDeletions: [MobilePendingDeletion]
    var playlistSnapshots: [UUID: String] = [:]
}

/// Two things at once: folders inside folders, changes during a sync, songs that leave while they are in the queue.
final class MobileLibraryCombinationsTests: XCTestCase {
    private var folder: URL!
    private var database: LibraryDatabase!

    override func setUpWithError() throws {
        try super.setUpWithError()
        folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("SonoKeepCombinations-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        database = try LibraryDatabase(inMemory: true)
    }

    override func tearDownWithError() throws {
        database?.closeSynchronously()
        try? FileManager.default.removeItem(at: folder)
        try super.tearDownWithError()
    }

    private var musicDirectory: URL { folder.appendingPathComponent("Music", isDirectory: true) }

    @MainActor
    private func makeImporter() -> MobileImportManager {
        MobileImportManager(
            database: database,
            musicDirectoryURL: musicDirectory,
            artworkCacheDirectoryURL: folder.appendingPathComponent("Artwork", isDirectory: true),
            shareInboxDirectoryURL: folder.appendingPathComponent("ShareInbox", isDirectory: true),
            linkedFoldersStore: LinkedFoldersStore(storageURL: folder.appendingPathComponent("linked-folders.json"))
        )
    }

    /// A short tone. Every `pitch` is another song, all of the same length.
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

    /// Links "Drive" with one rated song in "Drive/Artist", and then "Drive/Artist" too.
    @MainActor
    private func linkFolderInsideFolder(_ importer: MobileImportManager) async throws -> (song: Track, inner: URL) {
        let drive = folder.appendingPathComponent("Drive", isDirectory: true)
        let inner = drive.appendingPathComponent("Artist", isDirectory: true)
        try writeTone("Song.wav", pitch: 300, in: inner)
        await importer.importFileURLs([drive], linkFolderIfPossible: true)
        await importer.importFileURLs([inner], linkFolderIfPossible: true)
        XCTAssertEqual(importer.linkedFolders.count, 2)
        let songs = try await database.fetchAllTracks()
        XCTAssertEqual(songs.count, 1)
        let song = try XCTUnwrap(songs.first)
        try await database.setRating(trackID: song.id, rating: 80)
        return (song, inner)
    }

    // MARK: - Folders inside folders

    @MainActor
    func testARemovedSongDoesNotComeBackThroughTheFolderInsideItsFolder() async throws {
        let importer = makeImporter()
        let (song, _) = try await linkFolderInsideFolder(importer)
        let folders = importer.linkedFolders
        defer { for folder in folders { RemovedLinkedSongs.forget(folder: folder.id) } }
        _ = try await database.deleteMobileTracks(ids: [song.id], managedDirectory: musicDirectory)
        RemovedLinkedSongs.add([song])

        await importer.rescanLinkedFolders()
        var songs = try await database.fetchAllTracks()
        XCTAssertEqual(songs, [])

        // Not after the folder it belonged to was unlinked either.
        let owner = try XCTUnwrap(song.sourceID)
        await importer.unlinkFolder(id: owner)
        await importer.rescanLinkedFolders()
        songs = try await database.fetchAllTracks()
        XCTAssertEqual(songs, [])

        // Choosing a folder again asks for all of its songs.
        let left = try XCTUnwrap(importer.linkedFolders.first)
        await importer.importFileURLs([URL(fileURLWithPath: left.rootPath)], linkFolderIfPossible: true)
        songs = try await database.fetchAllTracks()
        XCTAssertEqual(songs.count, 1)
    }

    private func change(_ name: String, pitch: Double, in directory: URL) throws {
        try writeTone(name, pitch: pitch, in: directory)
        try FileManager.default.setAttributes(
            [.modificationDate: Date().addingTimeInterval(60)],
            ofItemAtPath: directory.appendingPathComponent(name).path
        )
    }

    @MainActor
    func testAFileChangedInAFolderInsideAFolderStaysOneSong() async throws {
        let importer = makeImporter()
        let (song, inner) = try await linkFolderInsideFolder(importer)
        // "Artist" is looked at before "Drive", which owns the song.
        try change("Song.wav", pitch: 900, in: inner)
        await importer.rescanLinkedFolders()

        let songs = try await database.fetchAllTracks()
        XCTAssertEqual(songs.map(\.id), [song.id])
        XCTAssertEqual(songs.first?.rating, 80)
        XCTAssertEqual(songs.first?.sourceID, song.sourceID)
        XCTAssertNotEqual(songs.first?.contentSHA256, song.contentSHA256)
    }

    @MainActor
    func testChoosingAFolderAgainAfterAFileChangedKeepsOneSong() async throws {
        let importer = makeImporter()
        let drive = folder.appendingPathComponent("Drive", isDirectory: true)
        try writeTone("Song.wav", pitch: 300, in: drive)
        await importer.importFileURLs([drive], linkFolderIfPossible: true)
        let first = try await database.fetchAllTracks()
        let song = try XCTUnwrap(first.first)
        try await database.setRating(trackID: song.id, rating: 80)

        try change("Song.wav", pitch: 900, in: drive)
        await importer.importFileURLs([drive], linkFolderIfPossible: true)

        let songs = try await database.fetchAllTracks()
        XCTAssertEqual(songs.map(\.id), [song.id])
        XCTAssertEqual(songs.first?.rating, 80)
        XCTAssertNotEqual(songs.first?.contentSHA256, song.contentSHA256)
    }

    @MainActor
    func testUnlinkingAFolderAroundAnotherKeepsTheSongsThatAreStillLinked() async throws {
        let importer = makeImporter()
        let (song, inner) = try await linkFolderInsideFolder(importer)
        try writeTone("Outside.wav", pitch: 700, in: inner.deletingLastPathComponent())
        await importer.rescanLinkedFolders()
        let before = try await database.fetchAllTracks()
        XCTAssertEqual(before.count, 2)

        await importer.unlinkFolder(id: try XCTUnwrap(song.sourceID))
        await importer.rescanLinkedFolders()

        let songs = try await database.fetchAllTracks()
        XCTAssertEqual(songs.map(\.id), [song.id], "Only the song that is in no linked folder any more has left")
        XCTAssertEqual(songs.first?.rating, 80)
        XCTAssertEqual(songs.first?.sourceID, importer.linkedFolders.first?.id)
        XCTAssertEqual(songs.first?.relativePath, "Song.wav")
        XCTAssertEqual(songs.first?.isOffline, false)
        XCTAssertEqual(importer.linkedFolders.first?.lastTrackCount, 1)
    }

    func testAFolderLinkedInsideAnotherShowsItsSongs() throws {
        let outer = LibrarySource(name: "Music", rootPath: "/drive/Music")
        let inner = LibrarySource(name: "Zappa", rootPath: "/drive/Music/Zappa")
        let song = Track(sourceID: outer.id, filePath: "/drive/Music/Zappa/Live/One.flac", title: "One")
        let later = Track(sourceID: inner.id, filePath: "/drive/Music/Zappa/Two.flac", title: "Two")
        let tree = MobileLibraryStore.buildFolderTree(
            tracks: [song, later], sources: [outer, inner], musicRootPath: "/app/Music"
        )
        XCTAssertEqual(tree.map(\.name), ["Music", "Zappa"])
        XCTAssertEqual(tree.map(\.totalTrackCount), [2, 2])
        let through = try XCTUnwrap(tree.first?.subfolders.first)
        XCTAssertEqual(through.path, tree.last?.path)
        XCTAssertEqual(through.songs, tree.last?.songs)
        XCTAssertEqual(tree.last?.subfolders.map(\.name), ["Live"])
    }

    @MainActor
    func testANewFolderWithTheNameOfARenamedOneIsAnotherFolder() async throws {
        let importer = makeImporter()
        let shelf = folder.appendingPathComponent("New Music", isDirectory: true)
        try writeTone("Old.wav", pitch: 300, in: shelf)
        await importer.importFileURLs([shelf], linkFolderIfPossible: true)
        let first = try await database.fetchAllTracks()
        let song = try XCTUnwrap(first.first)
        try await database.setRating(trackID: song.id, rating: 80)

        // Both can be done in the page that chooses a folder, so no scan comes in between.
        try FileManager.default.moveItem(at: shelf, to: folder.appendingPathComponent("Archive", isDirectory: true))
        try writeTone("Fresh.wav", pitch: 900, in: shelf)
        await importer.importFileURLs([shelf], linkFolderIfPossible: true)
        try XCTSkipIf(importer.linkedFolders.count == 1, "This system finds a folder by its path first")
        await importer.rescanLinkedFolders()

        let songs = try await database.fetchAllTracks()
        XCTAssertEqual(songs.count, 2)
        let kept = try XCTUnwrap(songs.first { $0.id == song.id })
        XCTAssertEqual(kept.rating, 80)
        XCTAssertTrue(kept.filePath.hasSuffix("/Archive/Old.wav"))
        XCTAssertFalse(kept.isOffline)
    }

    // MARK: - The queue

    @MainActor
    func testSongsThatLeaveTheLibraryLeaveTheQueueToo() async throws {
        let stays = Track(filePath: "/a.flac", title: "Stays"), leaves = Track(filePath: "/b.flac", title: "Leaves")
        try await database.upsertTracks([stays, leaves])
        let suite = "SonoKeepCombinations-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = MobileLibraryStore(database: database, inMemory: true, userDefaults: defaults)
        var gone = Set<UUID>()
        store.onTracksGone = { gone.formUnion($0) }
        await store.reload()
        XCTAssertEqual(gone, [])

        // A sync removes songs in the database, not through the library.
        try await database.deleteTracks(ids: [leaves.id])
        await store.reload()
        for _ in 0..<100 where gone.isEmpty { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(gone, [leaves.id])
    }

    // MARK: - Sync

    @MainActor
    private func makeSyncManager() -> MobileSyncManager {
        MobileSyncManager(
            database: database, pskStore: InMemorySyncPSKStore(),
            backgroundTasks: MobileSyncBackgroundTasks(
                checkpointStore: MobileSyncCheckpointStore(checkpointURL: folder.appendingPathComponent("checkpoint.json")),
                taskSubmitter: SilentTaskSubmitter()
            ),
            stateDirectoryURL: folder, localPeerID: "iphone-combinations", notificationCenter: NotificationCenter(),
            observeAppLifecycle: false
        )
    }

    /// The Mac asked to remove two songs. The user removed one in the library, and the other left with its linked folder.
    @MainActor
    func testSongsThatAreGoneAlreadyAreNotOfferedForRemoval() async throws {
        let songs = (0..<3).map { Track(filePath: "/\($0).flac", title: "Song \($0)") }
        try await database.upsertTracks([songs[2]])
        let asked = songs.map {
            MobilePendingDeletion(trackID: $0.id, title: $0.title, artist: "", album: "", fileSizeBytes: 1)
        }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .millisecondsSince1970
        try encoder.encode(SavedSyncState(pendingDeletions: asked))
            .write(to: folder.appendingPathComponent("mobile-sync-state.json"))
        let manager = makeSyncManager()
        XCTAssertEqual(manager.pendingDeletions.count, 3)

        manager.noteTracksRemovedOnDevice([songs[0].id])
        XCTAssertEqual(manager.pendingDeletions.map(\.trackID), [songs[1].id, songs[2].id])

        _ = try await manager.confirmPendingDeletions([songs[1].id])
        XCTAssertEqual(manager.pendingDeletions.map(\.trackID), [songs[2].id])
        let left = try await database.fetchTrack(id: songs[2].id)
        XCTAssertNotNil(left)
    }
}

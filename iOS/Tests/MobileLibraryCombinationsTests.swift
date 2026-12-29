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

/// A Mac on this machine on which only a playlist has changed.
private actor PlaylistMac: SyncServerHandler {
    let serverPeerID = "mac-combinations-01"
    let serverDisplayName = "Playlist Mac"
    let serverDeviceModel = "Mac15,10"
    private let playlist: ManualPlaylist

    init(playlist: ManualPlaylist) { self.playlist = playlist }

    func handleHello(_ hello: SyncHelloMessage, fromPeerID: String) async throws -> SyncHelloMessage {
        SyncHelloMessage(peerID: serverPeerID, displayName: serverDisplayName, deviceModel: serverDeviceModel)
    }

    func handleScopeGet(_ req: SyncScopeGetMessage, fromPeerID: String) async throws -> SyncScopeResponseMessage {
        SyncScopeResponseMessage(
            scope: SyncScopeConfiguration(syncEntireLibrary: true), matchedTrackCount: 1, estimatedTransferBytes: 0
        )
    }

    func handleScopeUpdate(_ req: SyncScopeUpdateMessage, fromPeerID: String) async throws -> SyncScopeResponseMessage {
        SyncScopeResponseMessage(scope: req.scope, matchedTrackCount: 1, estimatedTransferBytes: 0)
    }

    func handleChangeLog(_ req: SyncChangeLogRequestMessage, fromPeerID: String) async throws -> SyncChangeLogResponseMessage {
        SyncChangeLogResponseMessage(
            entries: [], latestSeq: 1, hasMore: false, tracks: [], manualPlaylists: [playlist], smartPlaylists: []
        )
    }

    func handleMutationPush(_ req: SyncMutationPushMessage, fromPeerID: String) async throws -> SyncMutationAckMessage {
        SyncMutationAckMessage(batchID: req.batchID, alreadyApplied: false, appliedCount: 0, serverLatestSeq: 1)
    }

    func handleFileChunk(_ req: SyncFileChunkRequestMessage, fromPeerID: String) async throws -> SyncFileChunkResponseMessage {
        throw SyncErrorMessage(code: .fileNotFound, message: "None")
    }

    func handleArtwork(_ req: SyncArtworkRequestMessage, fromPeerID: String) async throws -> SyncArtworkResponseMessage {
        throw SyncErrorMessage(code: .artworkNotFound, message: "None")
    }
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

    /// Older versions of the app read some files with a wrong length, or with none.
    @MainActor
    func testChoosingAFolderAgainKeepsASongThatWasStoredWithAWrongLength() async throws {
        let importer = makeImporter()
        let drive = folder.appendingPathComponent("Drive", isDirectory: true)
        try writeTone("Song.wav", pitch: 300, in: drive)
        await importer.importFileURLs([drive], linkFolderIfPossible: true)
        let first = try await database.fetchAllTracks()
        let song = try XCTUnwrap(first.first)
        try await database.setRating(trackID: song.id, rating: 80)

        try await database.changeMobileTracks([song.id]) { stored in
            stored.durationSeconds = 57
            return true
        }

        try change("Song.wav", pitch: 900, in: drive)
        await importer.importFileURLs([drive], linkFolderIfPossible: true)
        let songs = try await database.fetchAllTracks()
        XCTAssertEqual(songs.map(\.id), [song.id])
        XCTAssertEqual(songs.first?.rating, 80)
        XCTAssertEqual(songs.first?.durationSeconds ?? 0, song.durationSeconds, accuracy: 0.5)

        // Another song that was put in the place of the old one is a new song.
        let other = Track(filePath: "/a.mp3", durationSeconds: 20, title: "Other", album: "Album")
        var stored = Track(filePath: "/a.mp3", durationSeconds: 57, title: "Song", album: "Album")
        XCTAssertFalse(MobileImportManager.isEarlierVersion(stored, of: other))
        stored.durationSeconds = 0
        XCTAssertTrue(MobileImportManager.isEarlierVersion(stored, of: other))
        stored.cueTrackNumber = 3
        XCTAssertFalse(MobileImportManager.isEarlierVersion(stored, of: other), "One song of several in this file")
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

    // MARK: - Names

    @MainActor
    func testTwoSongsWithTheSameVeryLongNameAreBothAdded() async throws {
        let name = String(repeating: "a", count: 251) + ".wav"
        let one = folder.appendingPathComponent("One", isDirectory: true)
        let two = folder.appendingPathComponent("Two", isDirectory: true)
        try writeTone(name, pitch: 300, in: one)
        try writeTone(name, pitch: 900, in: two)
        let importer = makeImporter()
        await importer.importFileURLs(
            [one.appendingPathComponent(name), two.appendingPathComponent(name)], linkFolderIfPossible: false
        )
        XCTAssertEqual(importer.lastImportReport?.importedCount, 2)
        XCTAssertEqual(importer.lastImportReport?.failedItems, [])
        let songs = try await database.fetchAllTracks()
        XCTAssertTrue(songs.allSatisfy { FileManager.default.fileExists(atPath: $0.filePath) })

        let emoji = MobileImportManager.shortName(String(repeating: "👩‍🎤", count: 40) + ".flac")
        XCTAssertLessThanOrEqual(emoji.utf8.count, 240)
        XCTAssertTrue(emoji.hasSuffix("👩‍🎤.flac"))
        XCTAssertEqual(MobileImportManager.shortName(".Song é/1.mp3"), ".Song é/1.mp3")
    }

    // MARK: - Open pages

    /// The page of an artist whose name was corrected follows one of the songs. The name of the singer led elsewhere.
    @MainActor
    func testARenamedAlbumArtistIsFoundThroughASongWithAnotherSinger() async throws {
        let song = Track(
            filePath: "/a.flac", title: "Aria", artists: ["Soloist"], album: "Arias", albumArtists: ["Orchestra"]
        )
        try await database.upsertTrack(song)
        let suite = "SonoKeepCombinations-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = MobileLibraryStore(database: database, inMemory: true, userDefaults: defaults)
        await store.reload()
        XCTAssertNil(store.resolvedArtistKey(for: "Soloist"))
        var draft = MobileTagEditDraft()
        draft.albumArtists = .set(["City Orchestra"])
        try await store.applyTagEdits(draft, to: [song.id])
        XCTAssertEqual(store.listedArtist(of: song.id)?.name, "City Orchestra")
    }

    @MainActor
    func testTheNoteOfAnAlbumComesAlongWhenItIsRenamedAndStaysForUndo() async throws {
        let songs = (0..<2).map {
            Track(filePath: "/\($0).flac", title: "Song \($0)", artists: ["Artist"], album: "Low Tyde", albumArtists: ["Artist"])
        }
        try await database.upsertTracks(songs)
        let suite = "SonoKeepCombinations-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = MobileLibraryStore(database: database, inMemory: true, userDefaults: defaults)
        await store.reload()
        let before = try XCTUnwrap(store.album(containing: songs[0].id))
        _ = try await store.albumNotesStore.save(
            albumKey: LocalAlbumNotesStore.albumKey(for: before), albumTitle: before.title,
            albumArtist: before.albumArtist, note: "Bought in Lisbon"
        )
        var draft = MobileTagEditDraft()
        draft.album = .set("Low Tide")

        // Only one song: the album is still there, and so is its note.
        try await store.applyTagEdits(draft, to: [songs[0].id])
        let single = try XCTUnwrap(store.album(containing: songs[0].id))
        var note = await store.albumNotesStore.note(for: single)
        XCTAssertNil(note)

        try await store.applyTagEdits(draft, to: [songs[1].id])
        let after = try XCTUnwrap(store.album(containing: songs[1].id))
        XCTAssertNotEqual(after.id, before.id)
        note = await store.albumNotesStore.note(for: after)
        XCTAssertEqual(note?.note, "Bought in Lisbon")
        note = await store.albumNotesStore.note(for: before)
        XCTAssertEqual(note?.note, "Bought in Lisbon")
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
    private func makeSyncManager(notificationCenter: NotificationCenter = NotificationCenter()) -> MobileSyncManager {
        MobileSyncManager(
            database: database, pskStore: InMemorySyncPSKStore(),
            backgroundTasks: MobileSyncBackgroundTasks(
                checkpointStore: MobileSyncCheckpointStore(checkpointURL: folder.appendingPathComponent("checkpoint.json")),
                taskSubmitter: SilentTaskSubmitter()
            ),
            stateDirectoryURL: folder, localPeerID: "iphone-combinations", notificationCenter: notificationCenter,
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

    /// The page of the playlist kept the old songs until something else changed the library.
    @MainActor
    func testAPlaylistChangedOnTheMacIsShownWhenNoSongArrives() async throws {
        let playlist = ManualPlaylist(name: "Evening")
        let mac = PlaylistMac(playlist: playlist)
        let server = SyncServerListener(handler: mac, pskStore: InMemorySyncPSKStore())
        defer { Task { await server.stopAll() } }
        _ = try await server.startSyncListener(advertiseBonjour: false)
        let (code, pairingPort) = try await server.startPairingWindow()
        func loopback(_ port: UInt16) throws -> NWEndpoint {
            .hostPort(host: .ipv4(.loopback), port: try XCTUnwrap(NWEndpoint.Port(rawValue: port)))
        }
        let center = NotificationCenter()
        let manager = makeSyncManager(notificationCenter: center)
        let found = SyncDiscoveredMac(
            peerID: mac.serverPeerID, displayName: mac.serverDisplayName, endpoint: try loopback(pairingPort),
            txtRecords: ["pair": "1"]
        )
        try await manager.pair(with: found, sixDigitCode: code.code)
        let port = await server.syncPort
        let endpoint = try loopback(try XCTUnwrap(port))

        let isTold = expectation(forNotification: .sonoKeepMobileLibraryDidChange, object: nil, notificationCenter: center)
        isTold.assertForOverFulfill = false
        _ = try await manager.syncWithPeer(peerID: mac.serverPeerID, endpoint: endpoint)
        await fulfillment(of: [isTold], timeout: 30)
        let saved = try await database.fetchManualPlaylist(id: playlist.id)
        XCTAssertEqual(saved?.name, "Evening")
    }

    func testASongAddedToAPlaylistWhileTheMacsChangesArriveStays() async throws {
        let first = UUID(), mine = UUID(), fromMac = UUID()
        try await database.upsertManualPlaylist(ManualPlaylist(name: "Evening", trackIDs: [first]))
        let read = try await database.fetchManualPlaylists()
        let seen = try XCTUnwrap(read.first)
        var merged = seen
        merged.trackIDs = [first, fromMac]

        // The user adds a song between reading the playlist and saving it.
        var edited = seen
        edited.trackIDs = [first, mine]
        try await database.upsertManualPlaylist(edited)
        var isSaved = try await database.saveMergedPlaylist(merged, over: seen, from: "mac")
        XCTAssertFalse(isSaved)
        var now = try await database.fetchManualPlaylist(id: seen.id)
        XCTAssertEqual(now?.trackIDs, [first, mine])

        isSaved = try await database.saveMergedPlaylist(merged, over: try XCTUnwrap(now), from: "mac")
        XCTAssertTrue(isSaved)
        now = try await database.fetchManualPlaylist(id: seen.id)
        XCTAssertEqual(now?.trackIDs, [first, fromMac])

        // A playlist deleted meanwhile does not come back.
        try await database.deleteManualPlaylist(id: seen.id)
        isSaved = try await database.saveMergedPlaylist(merged, over: merged, from: "mac")
        XCTAssertFalse(isSaved)
    }

    /// The Mac's changes are merged into songs that were read before every file was looked at.
    func testWhatHappensToASongWhileTheMacsChangesArriveStays() async throws {
        let read = (0..<2).map { Track(filePath: "/\($0).flac", title: "Song \($0)", playCount: 4) }
        try await database.upsertTracks(read)
        var pulled: [UUID: Track] = [:]
        for var song in read {
            song.album = "From the Mac"
            pulled[song.id] = song
        }
        try await database.setLoved(trackID: read[0].id, isLoved: true)
        var played = read[0]
        played.isLoved = true
        played.lovedUpdatedAt = Date()
        played.playCount = 5
        try await database.upsertTrack(played)
        try await database.deleteTracks(ids: [read[1].id])

        try await database.savePulledSongs(
            pulled, playsWhenRead: [read[0].id: 4, read[1].id: 4], from: "mac"
        )
        let songs = try await database.fetchAllTracks()
        XCTAssertEqual(songs.map(\.id), [read[0].id], "The deleted song came back without its file")
        XCTAssertEqual(songs.first?.album, "From the Mac")
        XCTAssertEqual(songs.first?.isLoved, true)
        XCTAssertEqual(songs.first?.playCount, 5)

        let removed = try await database.saveSyncedSong(read[1].id, wasHere: true, from: "mac") { $0 ?? read[1] }
        XCTAssertNil(removed)
        let new = try await database.saveSyncedSong(read[1].id, wasHere: false, from: "mac") { $0 ?? read[1] }
        XCTAssertEqual(new?.id, read[1].id)
    }

    /// With two Macs in reach, automatic sync always chose the first one.
    @MainActor
    func testTheSecondMacInReachGetsItsTurn() async throws {
        for name in ["mac-a", "mac-b"] {
            try await database.upsertSyncPeer(SyncPeerRecord(peerID: name, displayName: name))
        }
        let manager = makeSyncManager()
        try await manager.reloadPairedPeers()
        let port = try XCTUnwrap(NWEndpoint.Port(rawValue: 9))
        let macs = ["mac-a", "mac-b"].map {
            SyncDiscoveredMac(
                peerID: $0, displayName: $0, endpoint: .hostPort(host: .ipv4(.loopback), port: port), txtRecords: [:]
            )
        }
        let now = Date()
        let first = try XCTUnwrap(manager.nextMacForAutoSync(among: macs, now: now))
        manager.lastAutoSyncCompletedAtByPeer[first] = now.addingTimeInterval(-3_600)
        let second = try XCTUnwrap(manager.nextMacForAutoSync(among: macs, now: now))
        XCTAssertNotEqual(first, second)
        manager.lastAutoSyncCompletedAtByPeer[second] = now.addingTimeInterval(-1_800)
        XCTAssertEqual(manager.nextMacForAutoSync(among: macs, now: now), first)
        XCTAssertEqual(manager.nextMacForAutoSync(among: macs.filter { $0.peerID == second }, now: now), second)

        // The first one was tried and failed. It must not be chosen again and again while the other one waits.
        manager.lastAutoSyncStartedAtByPeer[first] = now.addingTimeInterval(-60)
        XCTAssertEqual(manager.nextMacForAutoSync(among: macs, now: now), second)
    }
}

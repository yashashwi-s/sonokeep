import BackgroundTasks
import Combine
@testable import SonoKeepAudio
import SonoKeepCore
import SonoKeepSync
import UIKit
import XCTest
@testable import SonoKeep

private struct NoTasks: MobileBGTaskSubmitting {
    func submit(_ request: BGTaskRequest) async throws {}
    func cancel(identifier: String) {}
}

/// A phone with 4 GB ends the app at about 2 GB, and a simulator never does. These tests count what is kept in memory
/// for a large library instead.
@MainActor
final class MobileMemoryTests: XCTestCase {
    private nonisolated static func songs(_ count: Int, named name: String = "Song") -> [Track] {
        (0..<count).map { index in
            Track(
                filePath: "/Music/\(name)/\(index / 12)/\(index).flac",
                format: .flac,
                durationSeconds: 200,
                title: "\(name) \(index)",
                artists: ["Artist \(index / 120)"],
                album: "\(name) album \(index / 12)",
                genres: ["Genre \(index % 3)"],
                trackNumber: index % 12 + 1
            )
        }
    }

    private func makeDefaults() throws -> UserDefaults {
        let suite = "memory-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }
        return defaults
    }

    private func makePlayer(defaults: UserDefaults? = nil, database: LibraryDatabase? = nil) throws -> MobilePlaybackController {
        let defaults = try defaults ?? makeDefaults()
        return MobilePlaybackController(
            database: try database ?? LibraryDatabase(inMemory: true),
            engine: MobileAudioEngine(enableAudioSession: false),
            musicDirectoryURL: FileManager.default.temporaryDirectory,
            userDefaults: defaults, enableSystemIntegration: false
        )
    }

    // MARK: - The queue

    /// Every tap on another song of the same long list kept one more copy of the whole list for Undo.
    func testTappingThroughOneLongListKeepsNoSongsForUndo() async throws {
        let player = try makePlayer()
        defer { player.stopPlayback() }
        let list = Self.songs(3_000)
        for index in [5, 700, 2_999, 40] {
            await player.play(tracks: list, startingAt: index)
            XCTAssertEqual(player.currentQueueIndex, index)
        }
        XCTAssertEqual(player.songsKeptForUndo, 0, "All songs are still in the queue")
        for index in [2_999, 700, 5] {
            player.undoLastQueueMutation()
            XCTAssertEqual(player.queue.map(\.id), list.map(\.id))
            XCTAssertEqual(player.currentQueueIndex, index)
        }
        player.redoLastQueueMutation()
        XCTAssertEqual(player.currentQueueIndex, 700)
    }

    /// An album out of the list: the list has to come back whole, and in its order.
    func testAListComesBackAfterASongOutOfIt() async throws {
        let player = try makePlayer()
        defer { player.stopPlayback() }
        let list = Self.songs(600)
        await player.play(tracks: list, startingAt: 3)
        await player.play(tracks: Array(list[100..<112]), startingAt: 0)
        await player.play(tracks: Array(list.prefix(500)), startingAt: 0)
        player.undoLastQueueMutation()
        XCTAssertEqual(player.queue.map(\.id), list[100..<112].map(\.id))
        player.undoLastQueueMutation()
        XCTAssertEqual(player.queue.map(\.id), list.map(\.id))
        XCTAssertEqual(player.currentQueueIndex, 3)
        player.redoLastQueueMutation()
        player.redoLastQueueMutation()
        XCTAssertEqual(player.queue.map(\.id), list.prefix(500).map(\.id))
    }

    func testUndoNeverKeepsManyLargeQueues() async throws {
        let player = try makePlayer()
        defer { player.stopPlayback() }
        let lists = ["One", "Two", "Three", "Four"].map { Self.songs(20_000, named: $0) }
        for list in lists { await player.play(tracks: list, startingAt: 0) }
        XCTAssertLessThanOrEqual(player.songsKeptForUndo, MobilePlaybackController.mostSongsKeptForUndo)
        player.undoLastQueueMutation()
        XCTAssertEqual(player.queue.first?.title, "Three 0")
        player.undoLastQueueMutation()
        XCTAssertEqual(player.queue.first?.title, "Two 0")
        XCTAssertFalse(player.canUndoQueueMutation)
    }

    /// Every change of the queue still draws the pages that show it, also when only one song in it changes.
    func testAHeartInTheQueueReachesThePagesAndEveryCopyOfTheSong() async throws {
        var list = Self.songs(2_000)
        list.append(list[7])
        let database = try LibraryDatabase(inMemory: true)
        try await database.upsertTrack(list[7])
        let player = try makePlayer(database: database)
        defer { player.stopPlayback() }
        await player.play(tracks: list, startingAt: 7)
        await player.toggleLoveCurrentTrack()
        XCTAssertEqual(player.queue.indices.filter { player.queue[$0].isLoved }, [7, 2_000])

        var redraws = 0
        let watcher = player.objectWillChange.sink { redraws += 1 }
        defer { watcher.cancel() }
        var changed = list[9]
        changed.rating = 80
        player.syncUpdatedTracks([changed])
        XCTAssertGreaterThan(redraws, 0)
        XCTAssertEqual(player.queue[9].rating, 80)
        XCTAssertEqual(player.queue.map(\.id), list.map(\.id))
        redraws = 0
        player.enqueueLast([list[3]])
        XCTAssertGreaterThan(redraws, 0)
        XCTAssertEqual(player.queue.count, 2_002)
    }

    /// The start of the app read a queue of all songs from the disk before the library was read.
    func testALongQueueComesBackFromTheSongsOfTheLibrary() async throws {
        let store = try await makeStore(Self.songs(3_000))
        let defaults = try makeDefaults()
        let first = try makePlayer(defaults: defaults)
        defer { first.stopPlayback() }
        XCTAssertFalse(first.hasLongSessionToRestore)
        let list = Array(store.tracks.reversed())
        await first.play(tracks: list, startingAt: 1_200)
        first.checkpointSession()

        // This player's own database is empty, so the songs can only come from the library.
        let second = try makePlayer(defaults: defaults)
        defer { second.stopPlayback() }
        store.attachPlaybackController(second)
        await first.waitForSavedSession()
        XCTAssertTrue(second.hasLongSessionToRestore)
        await second.restoreLastSessionIfNeeded()
        XCTAssertEqual(second.queue.map(\.id), list.map(\.id))
        XCTAssertEqual(second.currentQueueIndex, 1_200)
        XCTAssertFalse(second.isPlaying)
    }

    /// The place in the song went to the system every second, for hours, with the screen off.
    func testTheLockScreenIsToldThePlaceOnlyWhenItsOwnCountIsOff() {
        typealias Player = MobilePlaybackController
        XCTAssertTrue(Player.needsNewPlace(0.5, told: 0, after: .greatestFiniteMagnitude, rate: 1), "Never told before")
        XCTAssertFalse(Player.needsNewPlace(12, told: 10, after: 2, rate: 1))
        XCTAssertFalse(Player.needsNewPlace(13, told: 10, after: 2, rate: 1.5))
        XCTAssertTrue(Player.needsNewPlace(12, told: 10, after: 8, rate: 1), "The music waited")
        XCTAssertTrue(Player.needsNewPlace(5, told: 10, after: 2, rate: 1), "A passage began again")
        XCTAssertTrue(Player.needsNewPlace(40, told: 10, after: 30, rate: 1), "Twice a minute in any case")
        XCTAssertTrue(Player.needsNewPlace(10, told: 10, after: -5, rate: 1), "The clock was set back")
    }

    /// The bar with the player kept the queue of the iPhone to notice changes, so every change copied all songs.
    func testThePlayerBarNoticesChangesOfTheQueueWithoutKeepingIt() async throws {
        let player = try makePlayer()
        defer { player.stopPlayback() }
        let list = Self.songs(300)
        await player.play(tracks: list, startingAt: 298)
        func state() -> IPadNowPlayingState {
            IPadNowPlayingState(from: player).withoutQueue(revision: player.queueRevision)
        }
        let before = state()
        XCTAssertTrue(before.queue.isEmpty)
        XCTAssertTrue(before.canSkipForward)
        XCTAssertEqual(before, state(), "Nothing changed")
        var changed = list[5]
        changed.rating = 60
        player.syncUpdatedTracks([changed])
        XCTAssertNotEqual(before, state(), "A song in the queue changed")
        player.removeQueueItem(at: [299])
        XCTAssertFalse(state().canSkipForward)
    }

    // MARK: - The library

    private func makeStore(
        _ songs: [Track], music: URL = MobileAppGroup.musicDirectoryURL
    ) async throws -> MobileLibraryStore {
        let database = try LibraryDatabase.inMemory()
        try await database.upsertTracks(songs)
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("memory-\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        let suite = "memory-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }
        let store = MobileLibraryStore(
            database: database,
            artworkCache: MobileArtworkCache(cacheDirectory: folder, database: database),
            musicDirectoryURL: music,
            userDefaults: defaults
        )
        await store.reload()
        return store
    }

    /// A song is about 1.3 KB. Artists, genres and folders each kept their own copy of every one.
    func testArtistsGenresFoldersAndSmartPlaylistsShareOneCopyOfASong() async throws {
        let store = try await makeStore(Self.songs(3_000))
        let everything = SmartPlaylist(
            name: "Not Loved",
            rootGroup: SmartRuleGroup(
                matchMode: .all,
                children: [.predicate(SmartRulePredicate(field: .isLoved, op: .isFalse))]
            )
        )
        try await store.upsertSmartPlaylist(everything)
        let isWorkedOut = await eventually { self.count(everything, in: store) == 3_000 }
        XCTAssertTrue(isWorkedOut)

        func check(_ moment: String) {
            var copies: [UUID: SharedSong] = [:]
            let artists = store.artists.flatMap(\.songs)
            let genres = store.genres.flatMap(\.songs)
            let folders = store.folders.flatMap(\.allSongsRecursive)
            XCTAssertEqual(artists.count, 3_000, moment)
            XCTAssertEqual(genres.count, 3_000, moment)
            XCTAssertEqual(folders.count, 3_000, moment)
            for item in artists { copies[item.id] = item }
            XCTAssertTrue(genres.allSatisfy { copies[$0.id] === $0 }, "Genres, \(moment)")
            XCTAssertTrue(folders.allSatisfy { copies[$0.id] === $0 }, "Folders, \(moment)")
            XCTAssertTrue(artists.allSatisfy { store.track(by: $0.id) == $0.song }, "Artists, \(moment)")
        }
        check("after reading the library")
        let id = store.tracks[1_234].id
        await store.setLoved(true, for: [id])
        check("after a heart")
        XCTAssertEqual(store.artists.flatMap(\.songs).first { $0.id == id }?.song.isLoved, true)
        store.groupArtistsByTrackArtist.toggle()
        let version = store.artistsVersion
        let isRegrouped = await eventually { store.artistsVersion != version }
        XCTAssertTrue(isRegrouped)
        check("after grouping the artists in another way")

        // The smart playlist loses the song that is loved now, and its page and its row agree.
        let isShorter = await eventually { self.count(everything, in: store) == 2_999 }
        XCTAssertTrue(isShorter)
        let current = try XCTUnwrap(store.smartPlaylist(by: everything.id))
        XCTAssertEqual(store.tracks(for: current).count, 2_999)
        XCTAssertFalse(store.tracks(for: current).contains { $0.id == id })
    }

    func testALongListIsPlayedWithTheNewestHearts() async throws {
        let store = try await makeStore(Self.songs(2_400))
        let list = store.tracks
        await store.setLoved(true, for: [list[1_500].id])
        var played: [Track] = []
        var place = 0
        store.onPlayTracks = { songs, index in
            played = songs
            place = index
        }
        store.play(tracks: list, startingAt: 1_499)
        let isPlayed = await eventually { !played.isEmpty }
        XCTAssertTrue(isPlayed)
        XCTAssertEqual(place, 1_499)
        XCTAssertEqual(played.map(\.id), list.map(\.id))
        XCTAssertEqual(played.filter(\.isLoved).map(\.id), [list[1_500].id])
    }

    /// One song of a list was deleted a moment ago. A tap on another one played the song after it.
    func testATapInAListThatLostASongPlaysTheTappedSong() async throws {
        let store = try await makeStore(Self.songs(3))
        let list = store.tracks
        var played: [Track] = []
        var place = 0
        store.onPlayTracks = { songs, index in
            played = songs
            place = index
        }
        store.play(list[1], among: [UUID()] + list.map(\.id))
        let isPlayed = await eventually { !played.isEmpty }
        XCTAssertTrue(isPlayed)
        XCTAssertEqual(played.map(\.id), list.map(\.id))
        XCTAssertEqual(place, 1)
    }

    /// The long list takes a moment to copy. A short one tapped right after it must not be pushed aside by it.
    func testTheLastOfTwoQuickTapsPlays() async throws {
        let store = try await makeStore(Self.songs(2_400))
        let list = store.tracks
        await store.setLoved(true, for: [list[0].id])
        var played: [Int] = []
        store.onPlayTracks = { songs, _ in played.append(songs.count) }
        store.play(tracks: list, startingAt: 0)
        store.play(tracks: Array(list.prefix(3)), startingAt: 0)
        let isPlayed = await eventually { !played.isEmpty }
        XCTAssertTrue(isPlayed)
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertEqual(played, [3])
    }

    func testAMemoryWarningLetsGoOfTheSortedCopyOfTheLibrary() async throws {
        let store = try await makeStore(Self.songs(50))
        store.cachedSongListResult = MobileLibraryStore.CachedSongListResult(
            query: SongListQuery(filter: .all, sort: .title, ascending: true, version: 1),
            tracks: store.tracks, indexByID: [:], anchors: []
        )
        NotificationCenter.default.post(name: UIApplication.didReceiveMemoryWarningNotification, object: nil)
        let isGone = await eventually { store.cachedSongListResult == nil }
        XCTAssertTrue(isGone)
        XCTAssertEqual(store.tracks.count, 50)
    }

    /// The start of the app read the whole library twice to find songs with the path of an older container.
    func testSongsOfAnOlderContainerAreFoundWhileTheLibraryIsReadOnce() async throws {
        let music = FileManager.default.temporaryDirectory
            .appendingPathComponent("memory-\(UUID().uuidString)/SonoKeepMobile/Music", isDirectory: true)
        let file = music.appendingPathComponent("Artist/Moved.flac")
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("song".utf8).write(to: file)
        addTeardownBlock { try? FileManager.default.removeItem(at: music) }
        let old = "/private/var/mobile/Containers/Shared/AppGroup/OLD/SonoKeepMobile/Music/Artist/Moved.flac"
        var songs = Self.songs(30)
        songs.append(Track(filePath: old, format: .flac, title: "Moved", artists: ["Artist"], album: "Album"))
        let store = try await makeStore(songs, music: music)
        XCTAssertEqual(store.tracks.count, 31)
        XCTAssertEqual(store.tracks.first { $0.title == "Moved" }?.filePath, file.path)
        XCTAssertEqual(store.tracks.filter { $0.title != "Moved" }.map(\.filePath).sorted(), songs.dropLast().map(\.filePath).sorted())
    }

    // MARK: - Import

    /// A long import kept the lyrics of every song in memory until its last one. They leave once a song is saved,
    /// and the library has to have all of them.
    func testALongImportHasTheLyricsOfEverySongInTheLibrary() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("memory-\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        let drive = folder.appendingPathComponent("Drive", isDirectory: true)
        for index in 0..<30 {
            let place = drive.appendingPathComponent("Album \(index / 6)", isDirectory: true)
            try FileManager.default.createDirectory(at: place, withIntermediateDirectories: true)
            try Self.tone(index).write(to: place.appendingPathComponent("Song \(index).wav"))
            try Data("[00:01.00]Words of song \(index)".utf8).write(to: place.appendingPathComponent("Song \(index).lrc"))
        }
        try Data("no music".utf8).write(to: drive.appendingPathComponent("notes.txt"))
        let database = try LibraryDatabase(inMemory: true)
        let importer = MobileImportManager(
            database: database,
            musicDirectoryURL: folder.appendingPathComponent("Music", isDirectory: true),
            artworkCacheDirectoryURL: folder.appendingPathComponent("Artwork", isDirectory: true),
            shareInboxDirectoryURL: folder.appendingPathComponent("ShareInbox", isDirectory: true),
            linkedFoldersStore: LinkedFoldersStore(storageURL: folder.appendingPathComponent("linked-folders.json"))
        )
        await importer.importFileURLs([drive], linkFolderIfPossible: true)
        XCTAssertEqual(importer.lastImportReport?.importedCount, 30)
        let songs = try await database.fetchAllTracks()
        XCTAssertEqual(songs.count, 30)
        for song in songs {
            let number = song.filePath.components(separatedBy: "Song ").last?.replacingOccurrences(of: ".wav", with: "") ?? ""
            let lyrics = try await database.fetchLyrics(trackID: song.id)
            XCTAssertEqual(lyrics.syncedLRC?.contains("Words of song \(number)"), true, song.filePath)
        }

        // The next look at the folder finds the same songs and nothing new.
        await importer.rescanLinkedFolders()
        let again = try await database.fetchAllTracks()
        XCTAssertEqual(Set(again.map(\.id)), Set(songs.map(\.id)))
    }

    private nonisolated static func tone(_ pitch: Int) -> Data {
        var samples = Data()
        for frame in 0..<8_000 {
            let value = Int16((frame * (pitch + 3)) % 2_000)
            withUnsafeBytes(of: value.littleEndian) { samples.append(contentsOf: $0) }
        }
        var file = Data()
        func text(_ value: String) { file.append(contentsOf: Array(value.utf8)) }
        func number<T: FixedWidthInteger>(_ value: T) {
            withUnsafeBytes(of: value.littleEndian) { file.append(contentsOf: $0) }
        }
        text("RIFF"); number(UInt32(36 + samples.count)); text("WAVE")
        text("fmt "); number(UInt32(16)); number(UInt16(1)); number(UInt16(1))
        number(UInt32(8_000)); number(UInt32(16_000)); number(UInt16(2)); number(UInt16(16))
        text("data"); number(UInt32(samples.count))
        file.append(samples)
        return file
    }

    // MARK: - Sync

    /// The page "What to Sync" kept every song of the library a second time, though it only shows names.
    func testTheListsToChooseFromHoldNamesAndNoSongs() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("memory-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        let database = try LibraryDatabase(inMemory: true)
        try await database.upsertTracks(Self.songs(240))
        let manager = MobileSyncManager(
            database: database, pskStore: InMemorySyncPSKStore(),
            backgroundTasks: MobileSyncBackgroundTasks(
                checkpointStore: MobileSyncCheckpointStore(checkpointURL: folder.appendingPathComponent("checkpoint.json")),
                taskSubmitter: NoTasks()
            ),
            stateDirectoryURL: folder, localPeerID: "iphone-memory", notificationCenter: NotificationCenter(),
            observeAppLifecycle: false
        )
        await manager.refreshScopeCatalog()
        let grouped = try await database.fetchGroupedAlbums()
        XCTAssertEqual(manager.availableAlbumsForScope.map(\.id), grouped.map(\.id))
        XCTAssertEqual(manager.availableAlbumsForScope.map(\.title), grouped.map(\.title))
        XCTAssertEqual(manager.availableAlbumsForScope.map(\.trackCount), grouped.map(\.trackCount))
        XCTAssertTrue(manager.availableAlbumsForScope.allSatisfy(\.tracks.isEmpty))
        XCTAssertEqual(manager.availableArtistsForScope, ["Artist 0", "Artist 1"])
    }

    func testShuffleKeepsEverySongOnce() {
        let list = Self.songs(5_000)
        let mixed = list.shuffled()
        XCTAssertNotEqual(mixed.map(\.id), list.map(\.id))
        XCTAssertEqual(mixed.count, list.count)
        XCTAssertEqual(Set(mixed.map(\.id)), Set(list.map(\.id)))
        XCTAssertTrue([Track]().shuffled().isEmpty)
    }

    private func count(_ playlist: SmartPlaylist, in store: MobileLibraryStore) -> Int {
        store.smartPlaylist(by: playlist.id).map { store.songCount(in: $0) } ?? 0
    }

    private func eventually(_ condition: () -> Bool) async -> Bool {
        for _ in 0..<500 {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return condition()
    }
}

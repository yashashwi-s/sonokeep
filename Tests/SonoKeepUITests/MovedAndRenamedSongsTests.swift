import XCTest
import SonoKeepTestSupport
@testable import SonoKeepCore
@testable import SonoKeepMetadata
@testable import SonoKeepUI

/// Songs that get another place, name or folder while the app is open. Each stays one song with its rating and playlists.
@MainActor
final class MovedAndRenamedSongsTests: XCTestCase {
    private var root: URL!
    private var state: AppState!

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("SonoKeepMovedSongs-\(UUID().uuidString)", isDirectory: true).standardizedFileURL
        let app = root.appendingPathComponent("App", isDirectory: true)
        try FileManager.default.createDirectory(at: app, withIntermediateDirectories: true)
        state = AppState(appDataDirectory: app, inMemory: false, launchOverrides: LaunchOverrides(suppressOnboarding: true))
        await state.ensureBootstrapped()
    }

    override func tearDown() async throws {
        state.folderWatcher.stopAll()
        await state.database.close()
        try? FileManager.default.removeItem(at: root)
    }

    private func place(_ path: String) -> URL { root.appendingPathComponent(path) }

    @discardableResult
    private func write(_ path: String, _ title: String, seconds: Double = 0.1) throws -> URL {
        try FileManager.default.createDirectory(at: place(path).deletingLastPathComponent(), withIntermediateDirectories: true)
        try TestFixtures.writeTaggedWAV(to: place(path), title: title, durationSeconds: seconds)
        return place(path)
    }

    private func folder(_ path: String) async throws -> LibrarySource {
        try FileManager.default.createDirectory(at: place(path), withIntermediateDirectories: true)
        let source = LibrarySource(name: path, rootPath: place(path).path, watchEnabled: false, lastScanDate: Date())
        try await state.database.upsertSource(source)
        state.sources = try await state.database.fetchSources()
        return source
    }

    private func rows(_ title: String? = nil) async throws -> [Track] {
        try await state.database.fetchAllTracks().filter { title == nil || $0.title == title }
    }

    func testASongMovedToAnotherMusicFolderKeepsItsRating() async throws {
        let inbox = try await folder("Inbox"), music = try await folder("Music")
        for (title, isOpen) in [("Closed", false), ("Open", true)] {
            let old = try write("Inbox/\(title).wav", title)
            await state.scanSource(inbox)
            let found = try await rows(title)
            let song = try XCTUnwrap(found.first)
            await state.setTrackRating(trackID: song.id, rating: 80)
            let new = place("Music/\(title).wav")
            try FileManager.default.moveItem(at: old, to: new)
            if isOpen {
                await state.handleFileWatchEvent(.added(url: new, sourceID: music.id))
                await state.handleFileWatchEvent(.removed(url: old, sourceID: inbox.id))
            } else {
                await state.scanSource(music)
                await state.scanSource(inbox)
            }
            let after = try await rows(title)
            XCTAssertEqual(after.map(\.id), [song.id], title)
            XCTAssertEqual(after.first?.rating, 80, title)
            XCTAssertEqual(after.first?.isOffline, false, title)
            XCTAssertEqual(after.first?.sourceID, music.id, title)
        }
    }

    /// Finder copies to another drive, and the first file is deleted afterwards.
    func testACopyTakesOverWhenTheFirstFileIsDeleted() async throws {
        let mac = try await folder("Mac"), drive = try await folder("Drive")
        for (title, isFolder) in [("Alone", false), ("Inside", true)] {
            let old = try write("Mac/\(title)/a.wav", title), new = place("Drive/\(title)/a.wav")
            await state.scanSource(mac)
            let found = try await rows(title)
            let song = try XCTUnwrap(found.first)
            await state.setTrackRating(trackID: song.id, rating: 80)
            let list = ManualPlaylist(name: title, trackIDs: [song.id])
            try await state.database.upsertManualPlaylist(list)
            try FileManager.default.createDirectory(at: new.deletingLastPathComponent(), withIntermediateDirectories: true)
            try FileManager.default.copyItem(at: old, to: new)
            let date = try FileManager.default.attributesOfItem(atPath: old.path)[.modificationDate] as? Date
            try FileManager.default.setAttributes([.modificationDate: try XCTUnwrap(date)], ofItemAtPath: new.path)
            await state.handleFileWatchEvent(.added(url: new, sourceID: drive.id))
            let both = try await rows(title)
            XCTAssertEqual(both.map(\.rating).sorted(), [0, 80], "a copy is a song of its own")

            try FileManager.default.removeItem(at: old.deletingLastPathComponent())
            await state.handleFileWatchEvent(isFolder
                ? .directoryRemoved(url: old.deletingLastPathComponent(), sourceID: mac.id)
                : .removed(url: old, sourceID: mac.id))
            let left = try await rows(title)
            XCTAssertEqual(left.map(\.filePath), [new.path])
            XCTAssertEqual(left.first?.rating, 80)
            let kept = try await state.database.fetchManualPlaylist(id: list.id)?.trackIDs
            XCTAssertEqual(kept, left.map(\.id))
            XCTAssertEqual(state.allTracks.filter { $0.title == title }.map(\.id), left.map(\.id))
        }
    }

    func testFilesAndFoldersNamedRightAfterTheyWereWrittenAreFound() async throws {
        let music = try await folder("Music")
        let song = try write("Music/song.wav", "Song")
        await state.handleFileWatchEvent(.renamed(from: place("Music/song.temp.wav"), to: song, sourceID: music.id))
        try write("Music/Album/inside.wav", "Inside")
        await state.handleFileWatchEvent(.directoryRenamed(from: place("Music/untitled folder"), to: place("Music/Album"), sourceID: music.id))
        let titles = try await rows().map(\.title).sorted()
        XCTAssertEqual(titles, ["Inside", "Song"])
    }

    func testASongOrFolderPutInPlaceOfAnotherIsListedOnce() async throws {
        let music = try await folder("Music")
        try write("Music/song.wav", "Old")
        try write("Music/song new.wav", "New")
        let inside = try write("Music/Album/a.wav", "Inside")
        await state.scanSource(music)
        for row in try await rows() where row.title != "New" { await state.setTrackRating(trackID: row.id, rating: 60) }
        let olds = try await rows("Old")
        let old = try XCTUnwrap(olds.first)
        try await state.database.upsertManualPlaylist(ManualPlaylist(name: "Mix", trackIDs: [old.id]))

        try FileManager.default.removeItem(at: place("Music/song.wav"))
        try FileManager.default.moveItem(at: place("Music/song new.wav"), to: place("Music/song.wav"))
        await state.handleFileWatchEvent(.renamed(from: place("Music/song new.wav"), to: place("Music/song.wav"), sourceID: music.id))

        try FileManager.default.removeItem(at: inside.deletingLastPathComponent())
        await state.handleFileWatchEvent(.directoryRemoved(url: place("Music/Album"), sourceID: music.id))
        try write("Music/Album 2/a.wav", "Better")
        await state.scanSource(music)
        try FileManager.default.moveItem(at: place("Music/Album 2"), to: place("Music/Album"))
        await state.handleFileWatchEvent(.directoryRenamed(from: place("Music/Album 2"), to: place("Music/Album"), sourceID: music.id))

        for _ in 0..<2 {
            let all = try await rows()
            XCTAssertEqual(all.map(\.title).sorted(), ["Better", "New"])
            XCTAssertEqual(all.map(\.rating), [60, 60])
            XCTAssertFalse(all.contains(where: \.isOffline))
            XCTAssertEqual(Set(state.allTracks.map(\.id)), Set(all.map(\.id)))
            let list = try await state.database.fetchManualPlaylists().first
            XCTAssertEqual(list?.trackIDs, all.filter { $0.title == "New" }.map(\.id))
            await state.scanSource(music)
        }
    }

    /// "01.wav" of a deleted album and "01.wav" of another one are two songs, also when the second gets the place of the first.
    func testAnotherSongUnderTheNameOfADeletedOneKeepsItsOwnRating() async throws {
        let music = try await folder("Music")
        for isFolder in [true, false] {
            let old = isFolder ? "Music/Disc/01.wav" : "Music/a.wav", new = isFolder ? "Music/New/01.wav" : "Music/b.wav"
            let place1 = isFolder ? place(old).deletingLastPathComponent() : place(old)
            let place2 = isFolder ? place(new).deletingLastPathComponent() : place(new)
            try write(old, "First \(isFolder)")
            try write(new, "Second \(isFolder)", seconds: 8)
            await state.scanSource(music)
            let firsts = try await rows("First \(isFolder)"), seconds = try await rows("Second \(isFolder)")
            var first = try XCTUnwrap(firsts.first), second = try XCTUnwrap(seconds.first)
            (second.rating, second.ratingUpdatedAt, second.playCount) = (40, Date(timeIntervalSince1970: 1_600_000_000), 2)
            (first.rating, first.ratingUpdatedAt, first.playCount) = (100, Date(timeIntervalSince1970: 1_700_000_000), 50)
            (first.title, first.userEditedFields) = ("Mine", [TrackMetadataField.title.rawValue])
            try await state.database.upsertTracks([first, second])

            try FileManager.default.removeItem(at: place1)
            await state.scanSource(music)
            try FileManager.default.moveItem(at: place2, to: place1)
            await state.handleFileWatchEvent(isFolder
                ? .directoryRenamed(from: place2, to: place1, sourceID: music.id)
                : .renamed(from: place2, to: place1, sourceID: music.id))
            await state.scanSource(music)
            let left = try await rows().filter { $0.filePath == place(old).path }
            XCTAssertEqual(left.map(\.title), ["Second \(isFolder)"])
            XCTAssertEqual(left.map(\.rating), [40])
            XCTAssertEqual(left.map(\.playCount), [2])
            XCTAssertEqual(left.map(\.isOffline), [false])
        }
    }

    func testAMusicFolderInsideAnotherKeepsItsSongsWhenItIsRenamed() async throws {
        let outer = try await folder("Music"), inner = try await folder("Music/Inner")
        try write("Music/Inner/b.wav", "B")
        await state.scanSource(inner)
        try FileManager.default.moveItem(at: place("Music/Inner"), to: place("Music/Other"))
        // Either of the two watchers can be the first to tell.
        await state.handleFileWatchEvent(.rescanRequired(directory: place("Music/Inner"), sourceID: inner.id))
        await state.handleFileWatchEvent(.directoryRenamed(from: place("Music/Inner"), to: place("Music/Other"), sourceID: outer.id))
        await state.handleFileWatchEvent(.rescanRequired(directory: place("Music/Inner"), sourceID: inner.id))
        let songs = try await rows()
        XCTAssertEqual(songs.map(\.filePath), [place("Music/Other/b.wav").path])
        XCTAssertEqual(songs.map(\.isOffline), [false])
        let folder = state.sources.first { $0.id == inner.id }
        XCTAssertEqual(folder?.rootPath, place("Music/Other").path)
        XCTAssertEqual(folder?.isOnline, true)
    }

    func testAScanOfAnUnchangedLibraryWritesNoSong() async throws {
        let outer = try await folder("Music"), inner = try await folder("Music/Inner")
        try write("Music/a.wav", "A")
        try write("Music/Inner/b.wav", "B")
        let gone = try write("Music/c.wav", "C")
        for source in [outer, inner] { await state.scanSource(source) }
        try FileManager.default.removeItem(at: gone)
        await state.scanSource(outer)
        let before = try await state.database.fetchChangeLog(afterSeq: 0, limit: 10_000).count
        for source in [outer, inner, outer] { await state.scanSource(source) }
        let after = try await state.database.fetchChangeLog(afterSeq: 0, limit: 10_000).count
        XCTAssertEqual(after, before)
        let away = try await rows().filter(\.isOffline).map(\.title)
        XCTAssertEqual(away, ["C"])
    }

    func testRemovingAFolderLeavesTheSongsThatAreInAnotherOneToo() async throws {
        let outer = try await folder("Music"), inner = try await folder("Music/Inner")
        try write("Music/Inner/b.wav", "B")
        await state.scanSource(inner)
        let songs = try await rows()
        let song = try XCTUnwrap(songs.first)
        await state.setTrackRating(trackID: song.id, rating: 40)
        await state.removeSource(inner, deleteTracks: true)
        let left = try await rows()
        XCTAssertEqual(left.map(\.id), [song.id])
        XCTAssertEqual(left.first?.rating, 40)
        XCTAssertEqual(left.first?.sourceID, outer.id)
        XCTAssertEqual(state.allTracks.map(\.id), [song.id])
    }

    func testAFolderAddedAgainAndThenReconnectedGivesItsSongsBack() async throws {
        let old = try await folder("Old")
        try write("Old/a.wav", "A")
        await state.scanSource(old)
        let songs = try await rows()
        let song = try XCTUnwrap(songs.first)
        await state.setTrackRating(trackID: song.id, rating: 80)
        try FileManager.default.moveItem(at: place("Old"), to: place("New"))
        await state.scanSource(old)
        // Copied to another disk, the file has another date and is taken for a new song.
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_600_000_000)], ofItemAtPath: place("New/a.wav").path)
        await state.addSource(url: place("New"))
        let both = try await rows()
        XCTAssertEqual(both.count, 2)

        let source = try XCTUnwrap(state.sources.first { $0.id == old.id })
        await state.reconnectSource(source, to: place("New"))
        XCTAssertEqual(state.sources.map(\.id), [old.id])
        let after = try await rows()
        XCTAssertEqual(after.map(\.id), [song.id])
        XCTAssertEqual(after.first?.rating, 80)
        XCTAssertEqual(after.first?.isOffline, false)
    }

    /// "Music" becomes "Music old" and "Music new" becomes "Music" while the app is closed.
    func testFoldersThatPassOnTheirNamesKeepTheirSongs() async throws {
        var folders: [LibrarySource] = []
        for (path, title) in [("Music", "First"), ("Music new", "Second")] {
            var source = try await folder(path)
            try write("\(path)/01.wav", title)
            guard let bookmark = try? place(path).bookmarkData(options: [.withSecurityScope], includingResourceValuesForKeys: nil, relativeTo: nil) else {
                throw XCTSkip("Bookmarks are not available here")
            }
            source.bookmarkData = bookmark
            try await state.database.upsertSource(source)
            folders.append(source)
            await state.scanSource(source)
        }
        state.sources = try await state.database.fetchSources()
        for row in try await rows() { await state.setTrackRating(trackID: row.id, rating: row.title == "First" ? 80 : 40) }
        let before = try await rows()
        try FileManager.default.moveItem(at: place("Music"), to: place("Music old"))
        try FileManager.default.moveItem(at: place("Music new"), to: place("Music"))
        // macOS may look at the old path of a bookmark first and take the folder that is there now. SonoKeep cannot know better.
        var isStale = false
        let found = try URL(
            resolvingBookmarkData: XCTUnwrap(folders[0].bookmarkData), options: [.withSecurityScope], relativeTo: nil,
            bookmarkDataIsStale: &isStale
        )
        try XCTSkipIf(found.lastPathComponent != "Music old", "This macOS finds a folder by its path first: \(found.path)")
        // The answer for the second folder comes first, when the library still has the first one in its place.
        let first = folders[0].id
        state.onFolderLookupForTesting = { if $0 == first { Thread.sleep(forTimeInterval: 0.3) } }
        _ = await state.resolveSecurityScopedBookmarksForSources()
        state.onFolderLookupForTesting = nil
        for source in state.sources { await state.scanSource(source) }

        XCTAssertEqual(Set(state.sources.map(\.id)), Set(folders.map(\.id)))
        let after = try await rows()
        XCTAssertEqual(Set(after.map(\.id)), Set(before.map(\.id)))
        XCTAssertEqual(after.first { $0.title == "First" }?.rating, 80)
        XCTAssertEqual(after.first { $0.title == "First" }?.filePath.hasSuffix("/Music old/01.wav"), true)
        XCTAssertEqual(after.first { $0.title == "Second" }?.rating, 40)
        XCTAssertEqual(after.first { $0.title == "Second" }?.filePath.hasSuffix("/Music/01.wav"), true)
        XCTAssertFalse(after.contains(where: \.isOffline))
    }

    func testAMusicFolderRemovedDuringItsScanDoesNotComeBack() async throws {
        let music = try await folder("Music")
        try write("Music/a.wav", "A")
        let state = try XCTUnwrap(self.state)
        // The song is listed at once, and the scan still has its end before it.
        let removal = Task { @MainActor in
            await yieldUntil { !state.allTracks.isEmpty }
            await state.removeSource(music, deleteTracks: true)
        }
        await state.scanSource(music)
        await removal.value
        let folders = try await state.database.fetchSources()
        XCTAssertTrue(folders.isEmpty)
        let songs = try await rows()
        XCTAssertTrue(songs.isEmpty)
    }

    /// Lets a scan wait for the library while the folder goes away, so that the scan fails before it has read anything.
    private func scanWhile(_ music: LibrarySource, _ change: () async throws -> Void) async throws {
        let state = try XCTUnwrap(self.state), database = state.database
        let busy = Task.detached { await database.keepBusy(for: 1) }
        try await Task.sleep(for: .milliseconds(50))
        let scan = Task { @MainActor in await state.scanSource(music) }
        try await Task.sleep(for: .milliseconds(400))
        try await change()
        await scan.value
        await busy.value
    }

    func testAMusicFolderRemovedAndGoneDuringItsScanDoesNotComeBack() async throws {
        let music = try await folder("Music")
        try write("Music/a.wav", "A")
        try await scanWhile(music) {
            try FileManager.default.moveItem(at: place("Music"), to: place("Gone"))
            await state.removeSource(music, deleteTracks: true)
        }
        let folders = try await state.database.fetchSources()
        XCTAssertTrue(folders.isEmpty)
        XCTAssertTrue(state.sources.isEmpty)
    }

    func testAMusicFolderThatGetsAnotherPlaceDuringItsScanStaysThere() async throws {
        let music = try await folder("Music")
        try write("Music/a.wav", "A")
        await state.scanSource(music)
        try await scanWhile(music) {
            try FileManager.default.moveItem(at: place("Music"), to: place("New"))
            await state.reconnectSource(music, to: place("New"))
        }
        let folders = try await state.database.fetchSources()
        XCTAssertEqual(folders.map { URL(fileURLWithPath: $0.rootPath).lastPathComponent }, ["New"])
        XCTAssertEqual(folders.map(\.isOnline), [true])
        let songs = try await rows()
        XCTAssertEqual(songs.map { $0.filePath.hasSuffix("/New/a.wav") }, [true])
        XCTAssertEqual(songs.map(\.isOffline), [false])
    }

    /// Quit waits for edits, up to half a minute. Reading a folder is none.
    func testReadingARenamedFolderDoesNotCountAsAnEdit() async throws {
        let music = try await folder("Music")
        try write("Music/Album/a.wav", "A")
        let state = try XCTUnwrap(self.state)
        var edits: Set<Int> = []
        let watch = Task { @MainActor in
            while !Task.isCancelled {
                if state.isScanning { edits.insert(state.activeWriteOperationCount) }
                await Task.yield()
            }
        }
        await state.handleFileWatchEvent(.directoryRenamed(from: place("Music/untitled folder"), to: place("Music/Album"), sourceID: music.id))
        watch.cancel()
        XCTAssertEqual(edits, [0])
        XCTAssertEqual(state.activeWriteOperationCount, 0)
        let songs = try await rows()
        XCTAssertEqual(songs.map(\.title), ["A"])
    }

    func testAFolderAddedAgainThroughALinkIsTheSameFolder() async throws {
        let music = try await folder("Music")
        try write("Music/a.wav", "A")
        try FileManager.default.createSymbolicLink(at: place("Link"), withDestinationURL: place("Music"))
        await state.addSource(url: place("Link"))
        XCTAssertEqual(state.sources.map(\.id), [music.id])
        let songs = try await rows()
        XCTAssertEqual(songs.map(\.filePath), [place("Music/a.wav").path])
    }

    /// Music on another drive, with a link to it where the music used to be. The folder was empty.
    func testAFolderThatIsALinkHasItsSongs() async throws {
        try write("Drive/Album/a.wav", "A")
        try FileManager.default.createSymbolicLink(at: place("Link"), withDestinationURL: place("Drive"))
        await state.addSource(url: place("Link"))
        let first = try await rows()
        XCTAssertEqual(first.map(\.filePath), [place("Link/Album/a.wav").path])
        await state.scanSource(try XCTUnwrap(state.sources.first))
        let again = try await rows()
        XCTAssertEqual(again.map(\.id), first.map(\.id))
        XCTAssertEqual(again.map(\.isOffline), [false])
    }

    /// Songs came from another player first, and their folder is chosen after that. The disk has "ö" as two signs, the library
    /// of the other player as one. Every such song was there twice, and the new one had no plays and no heart.
    func testAFolderAddedAfterAnImportFindsTheImportedSongs() async throws {
        for name in ["Björk/Jóga", "Bach/Air"] {
            let title = (name as NSString).lastPathComponent
            try write("Music/\(name).wav".decomposedStringWithCanonicalMapping, title)
            let path = place("Music").path + "/\(name).wav".precomposedStringWithCanonicalMapping
            var song = Track(filePath: path, format: .wav, title: title)
            song.playCount = 12
            song.isLoved = true
            try await state.database.upsertTracks([song])
            try await state.database.upsertManualPlaylist(ManualPlaylist(name: title, trackIDs: [song.id]))
            await state.addSource(url: place("Music"))
            let found = try await rows(title), lists = try await state.database.fetchManualPlaylists()
            XCTAssertEqual(found.map(\.id), [song.id], title)
            XCTAssertEqual(found.first?.playCount, 12, title)
            XCTAssertEqual(found.first?.isLoved, true, title)
            XCTAssertEqual(found.first?.sourceID, state.sources.first?.id, title)
            XCTAssertEqual(lists.first { $0.name == title }?.trackIDs, [song.id], title)
        }
    }

    func testTheOnlyFileOfTwoEntriesNeverGoesToTheTrash() async throws {
        let file = try write("Music/a.wav", "A")
        try FileManager.default.createSymbolicLink(at: place("Link"), withDestinationURL: place("Music"))
        let kept = Track(filePath: file.path, format: .wav, title: "A", artists: ["X"])
        let twin = Track(filePath: place("Link/a.wav").path, format: .wav, title: "A", artists: ["X"])
        let copy = Track(filePath: try write("Music/copy.wav", "A").path, format: .wav, title: "A", artists: ["X"])
        try await state.database.upsertTracks([kept, twin, copy])
        let plan = await DuplicateTrashPlan.make(kept: [kept], duplicates: [twin, copy], database: state.database)
        XCTAssertEqual(plan.fileURLs.map(\.lastPathComponent), ["copy.wav"])
    }
}

private extension LibraryDatabase {
    /// As a long write does.
    func keepBusy(for seconds: Double) { Thread.sleep(forTimeInterval: seconds) }
}

import SonoKeepCore
import SonoKeepMetadata
import XCTest
@testable import SonoKeep

/// Days with a music library that do not go as planned: a drive that comes back elsewhere, a phone that is locked, a
/// heart in the middle of an import.
final class MobileJourneyTests: XCTestCase {
    private var folder: URL!
    private var music: URL!
    private var database: LibraryDatabase!
    private var links: LinkedFoldersStore!

    override func setUpWithError() throws {
        try super.setUpWithError()
        folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("SonoKeepJourney-\(UUID().uuidString)", isDirectory: true)
        music = folder.appendingPathComponent("Music", isDirectory: true)
        try FileManager.default.createDirectory(at: music, withIntermediateDirectories: true)
        database = try LibraryDatabase(inMemory: true)
        links = LinkedFoldersStore(storageURL: folder.appendingPathComponent("linked-folders.json"))
    }

    override func tearDownWithError() throws {
        database?.closeSynchronously()
        try? FileManager.default.removeItem(at: folder)
        try super.tearDownWithError()
    }

    @MainActor
    private func makeImporter() -> MobileImportManager {
        MobileImportManager(
            database: database,
            musicDirectoryURL: music,
            artworkCacheDirectoryURL: folder.appendingPathComponent("Artwork", isDirectory: true),
            shareInboxDirectoryURL: folder.appendingPathComponent("ShareInbox", isDirectory: true),
            linkedFoldersStore: links
        )
    }

    /// A short tone. Every `pitch` is another song.
    @discardableResult
    private func writeTone(_ name: String, pitch: Double, in directory: URL) throws -> URL {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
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
        let url = directory.appendingPathComponent(name)
        try file.write(to: url)
        return url
    }

    // MARK: - Hearts and ratings while something else works on the same songs

    func testAChangeOfManySongsStartsFromWhatTheLibraryHoldsNow() async throws {
        var first = Track(filePath: "/music/one.flac", title: "One")
        first.lyricsPlain = "Words"
        let second = Track(filePath: "/music/two.flac", title: "Two")
        try await database.upsertTracks([first, second])
        try await database.setLoved(trackID: first.id, isLoved: true)
        let firstID = first.id
        let changed = try await database.changeMobileTracks([first.id, second.id]) { track in
            guard track.id == firstID else { return false }
            track.isOffline = true
            return true
        }
        XCTAssertEqual(changed.map(\.id), [first.id])
        let row = try await database.fetchTrack(id: first.id)
        XCTAssertEqual(row?.isOffline, true)
        XCTAssertEqual(row?.isLoved, true)
        XCTAssertEqual(row?.lyricsPlain, "Words", "Lyrics are left out of the quick read, and must stay")
        let other = try await database.fetchTrack(id: second.id)
        XCTAssertEqual(other?.isOffline, false)
    }

    /// The Mastering Atlas wrote a song back that was deleted while it was measured.
    func testADeletedSongDoesNotComeBackWithALateChange() async throws {
        let song = Track(filePath: "/music/one.flac", title: "One")
        try await database.upsertTracks([song])
        try await database.deleteTracks(ids: [song.id])
        let changed = try await database.changeMobileTracks([song.id]) { track in
            track.dynamicRangeDR = 12
            return true
        }
        XCTAssertTrue(changed.isEmpty)
        let count = try await database.fetchTrackCount()
        XCTAssertEqual(count, 0)
    }

    // MARK: - A linked drive that goes away and comes back

    /// Links `Drive/Music` with one rated song, "Song.wav".
    @MainActor
    private func linkOneRatedSong(with importer: MobileImportManager) async throws -> (drive: URL, song: Track) {
        let drive = folder.appendingPathComponent("Drive/Music", isDirectory: true)
        try writeTone("Song.wav", pitch: 440, in: drive)
        await importer.importFileURLs([drive], linkFolderIfPossible: true)
        let songs = try await database.fetchAllTracks()
        let id = try XCTUnwrap(songs.first).id
        try await database.setRating(trackID: id, rating: 80)
        let rated = try await database.fetchTrack(id: id)
        return (drive, try XCTUnwrap(rated))
    }

    @MainActor
    func testASongOnAnUnpluggedDriveDoesNotBecomeAnotherSongOfTheSameName() async throws {
        let importer = makeImporter()
        let (drive, song) = try await linkOneRatedSong(with: importer)
        // Another song with the same file name was copied into SonoKeep.
        try writeTone("Song.wav", pitch: 700, in: music)
        try FileManager.default.removeItem(at: drive)

        XCTAssertNil(MobileTrackPathResolver.resolveFileURL(for: song, musicDirectoryURL: music, linkedFolders: links))
        _ = await MobileTrackPathResolver.repairRelocatedContainerPaths(
            in: database, musicDirectoryURL: music, linkedFolders: links
        )
        let row = try await database.fetchTrack(id: song.id)
        XCTAssertEqual(row?.filePath, song.filePath)
        XCTAssertEqual(row?.rating, 80)
        let sources = try await database.fetchSources()
        XCTAssertEqual(sources.map(\.rootPath), links.allRecords().map(\.rootPath), "The linked folder is called Music too")
    }

    @MainActor
    func testADriveThatComesBackUnderAnotherPathBringsItsSongsBack() async throws {
        let importer = makeImporter()
        let (drive, song) = try await linkOneRatedSong(with: importer)
        let playlist = ManualPlaylist(name: "Kept", trackIDs: [song.id])
        try await database.upsertManualPlaylist(playlist)
        // A copy, not a move: iOS would follow a moved folder by itself.
        let elsewhere = folder.appendingPathComponent("Other Port/Records", isDirectory: true)
        try writeTone("Song.wav", pitch: 440, in: elsewhere)
        try FileManager.default.removeItem(at: drive)
        await importer.rescanLinkedFolders()
        let away = try await database.fetchTrack(id: song.id)
        XCTAssertEqual(away?.isOffline, true)

        await importer.importFileURLs([elsewhere], linkFolderIfPossible: true)
        XCTAssertEqual(importer.lastImportReport?.importedCount, 1)
        XCTAssertEqual(importer.lastImportReport?.duplicatesSkipped, 0)
        // The old link no longer leads anywhere. Removing it takes no songs along.
        let old = try XCTUnwrap(importer.linkedFolders.first { !$0.isCurrentlyAvailable })
        await importer.unlinkFolder(id: old.id)

        let songs = try await database.fetchAllTracks()
        XCTAssertEqual(songs.map(\.id), [song.id])
        XCTAssertEqual(songs.first?.rating, 80)
        XCTAssertEqual(songs.first?.isOffline, false)
        XCTAssertEqual(songs.first?.filePath.hasSuffix("/Other Port/Records/Song.wav"), true)
        XCTAssertEqual(songs.first?.relativePath, "Song.wav")
        let kept = try await database.fetchManualPlaylist(id: playlist.id)
        XCTAssertEqual(kept?.trackIDs, [song.id])
    }

    @MainActor
    func testAFileAddedAgainAfterItsDriveIsGoneMakesTheSongPlayAgain() async throws {
        let importer = makeImporter()
        let (drive, song) = try await linkOneRatedSong(with: importer)
        let file = try writeTone("From Mail.wav", pitch: 440, in: folder.appendingPathComponent("Files"))
        await importer.importFileURLs([file], linkFolderIfPossible: false)
        XCTAssertEqual(importer.lastImportReport?.duplicatesSkipped, 1, "Its file is still there")

        try FileManager.default.removeItem(at: drive)
        await importer.rescanLinkedFolders()
        await importer.importFileURLs([file], linkFolderIfPossible: false)
        XCTAssertEqual(importer.lastImportReport?.importedCount, 1)
        let songs = try await database.fetchAllTracks()
        XCTAssertEqual(songs.map(\.id), [song.id])
        XCTAssertEqual(songs.first?.rating, 80)
        XCTAssertEqual(songs.first?.isOffline, false)
        XCTAssertNil(songs.first?.sourceID)
        let path = try XCTUnwrap(songs.first?.filePath)
        XCTAssertTrue(path.hasSuffix("/Music/From Mail.wav") && FileManager.default.fileExists(atPath: path))
    }

    /// Paths on an iPhone begin with /private/var, those in the library with /var.
    @MainActor
    func testASongThatWentBackToICloudIsRecognisedAndDoesNotHideARemovedOne() async throws {
        let drive = URL(fileURLWithPath: "/private/tmp/SonoKeepJourney-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: drive) }
        for index in 0..<3 { try writeTone("Song \(index).wav", pitch: 300 + Double(index) * 40, in: drive) }
        let importer = makeImporter()
        await importer.importFileURLs([drive], linkFolderIfPossible: true)
        let count = try await database.fetchTrackCount()
        XCTAssertEqual(count, 3)

        // iOS made room, and the user deleted another song.
        try FileManager.default.removeItem(at: drive.appendingPathComponent("Song 0.wav"))
        try Data("stand-in".utf8).write(to: drive.appendingPathComponent(".Song 0.wav.icloud"))
        try FileManager.default.removeItem(at: drive.appendingPathComponent("Song 1.wav"))
        importer.downloadFromCloud = { _ in
            XCTFail("A song the library knows is not downloaded again")
            return false
        }
        await importer.rescanLinkedFoldersNow()
        let songs = try await database.fetchAllTracks()
        XCTAssertEqual(songs.count, 2)
        XCTAssertEqual(songs.filter(\.isOffline).map { URL(fileURLWithPath: $0.filePath).lastPathComponent }, ["Song 0.wav"])
    }

    // MARK: - A song from Mail or AirDrop

    /// iOS puts a copy of the song into a folder of the app that nobody can see, and never deletes it. Every song opened
    /// this way took its space twice, for good.
    @MainActor
    func testASongFromAirDropDoesNotStayOnTheDeviceTwice() async throws {
        let inbox = folder.appendingPathComponent("Documents/Inbox", isDirectory: true)
        let importer = makeImporter()
        importer.handedOverDirectoryURL = inbox
        func left() throws -> [String] { try FileManager.default.contentsOfDirectory(atPath: inbox.path).sorted() }

        let song = try writeTone("Song.wav", pitch: 440, in: inbox)
        let added = await importer.addOpenedFile(song)
        let kept = try XCTUnwrap(added)
        XCTAssertTrue(FileManager.default.fileExists(atPath: kept.filePath))
        XCTAssertEqual(try left(), [])

        // The same song once more: the library has it already.
        let copy = try writeTone("Song 2.wav", pitch: 440, in: inbox)
        let again = await importer.addOpenedFile(copy)
        XCTAssertEqual(again?.id, kept.id)
        XCTAssertEqual(try left(), [])

        // Without room for it the song is not lost.
        importer.availableBytesProviderForTesting = { _ in 0 }
        let new = try writeTone("New.wav", pitch: 550, in: inbox)
        let refused = await importer.addOpenedFile(new)
        XCTAssertNil(refused)
        XCTAssertEqual(try left(), [])
        XCTAssertEqual(importer.retryableFileCount, 1)
        importer.availableBytesProviderForTesting = nil
        await importer.retryFailedImports()
        XCTAssertEqual(importer.retryableFileCount, 0)
        var count = try await database.fetchTrackCount()
        XCTAssertEqual(count, 2)

        // The library knows the song, but its file is gone and there is no room for the new one: it waits too.
        try FileManager.default.removeItem(atPath: kept.filePath)
        importer.availableBytesProviderForTesting = { _ in 0 }
        let back = try writeTone("Back.wav", pitch: 440, in: inbox)
        _ = await importer.addOpenedFile(back)
        XCTAssertEqual(try left(), [])
        XCTAssertEqual(importer.retryableFileCount, 1)
        importer.availableBytesProviderForTesting = nil
        await importer.retryFailedImports()
        XCTAssertEqual(importer.retryableFileCount, 0)
        let found = try await database.fetchTrack(id: kept.id)
        XCTAssertTrue(FileManager.default.fileExists(atPath: found?.filePath ?? ""))

        // A file somebody opened in its own place stays there.
        let outside = try writeTone("Outside.wav", pitch: 660, in: folder.appendingPathComponent("Files"))
        let third = await importer.addOpenedFile(outside)
        XCTAssertNotNil(third)
        XCTAssertTrue(FileManager.default.fileExists(atPath: outside.path))

        // What stayed when iOS ended the app goes too, except a file that is just being opened.
        try writeTone("Old.wav", pitch: 440, in: inbox)
        try writeTone("Unknown.wav", pitch: 770, in: inbox)
        await importer.clearHandedOverFiles()
        XCTAssertEqual(try left(), ["Old.wav", "Unknown.wav"])
        await importer.clearHandedOverFiles(olderThan: 0)
        XCTAssertEqual(try left(), [])
        XCTAssertEqual(importer.retryableFileCount, 1, "A song the library does not have waits to be tried again")
        count = try await database.fetchTrackCount()
        XCTAssertEqual(count, 3)
    }

    // MARK: - Songs with the same file name

    /// The words of a song lie beside it in the Music folder, under the same name. They stayed when it was removed, and
    /// the next "01 Intro" showed them as its own. So did "01 Intro.flac" beside "01 Intro.mp3" of another album.
    @MainActor
    func testASongDoesNotShowTheLyricsOfAnotherWithTheSameFileName() async throws {
        let importer = makeImporter()
        let first = folder.appendingPathComponent("First", isDirectory: true)
        let song = try writeTone("01 Intro.wav", pitch: 440, in: first)
        try "[00:01.00]Words of the first song".write(
            to: first.appendingPathComponent("01 Intro.lrc"), atomically: true, encoding: .utf8
        )
        await importer.importFileURLs([song], linkFolderIfPossible: false)
        let added = try await database.fetchAllTracks()
        XCTAssertEqual(added.count, 1)
        XCTAssertTrue(FileManager.default.fileExists(atPath: music.appendingPathComponent("01 Intro.lrc").path))

        // Another song, with another ending, while the first is still there. The name of a file does not say what is in it.
        let second = try writeTone("01 Intro.wave", pitch: 550, in: folder.appendingPathComponent("Second"))
        await importer.importFileURLs([second], linkFolderIfPossible: false)
        var others = try await database.fetchAllTracks().filter { $0.id != added.first?.id }
        XCTAssertEqual(others.count, 1)
        XCTAssertNil(others.first?.lyricsSyncedLRC)
        let path = try XCTUnwrap(others.first?.filePath)
        XCTAssertNil(LyricsManager.readSidecarLyrics(for: URL(fileURLWithPath: path)))

        // The first song is removed, and a third one comes under its name.
        let left = try await database.deleteMobileTracks(ids: added.map(\.id), managedDirectory: music)
        XCTAssertEqual(left, 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: music.appendingPathComponent("01 Intro.lrc").path))
        let third = try writeTone("01 Intro.wav", pitch: 660, in: folder.appendingPathComponent("Third"))
        await importer.importFileURLs([third], linkFolderIfPossible: false)
        let known = Set(others.map(\.id))
        others = try await database.fetchAllTracks().filter { !known.contains($0.id) }
        XCTAssertEqual(others.count, 1)
        XCTAssertNil(others.first?.lyricsSyncedLRC)
    }

    // MARK: - A locked device

    @MainActor
    func testASongFromMailCanBeReadWhileTheDeviceIsLocked() async throws {
        func protection(of url: URL) -> FileProtectionType? {
            (try? FileManager.default.attributesOfItem(atPath: url.path))?[.protectionKey] as? FileProtectionType
        }
        let file = try writeTone("Attachment.wav", pitch: 440, in: folder.appendingPathComponent("Mail"))
        try FileManager.default.setAttributes([.protectionKey: FileProtectionType.complete], ofItemAtPath: file.path)
        try XCTSkipUnless(protection(of: file) == .complete, "This simulator keeps no protection")

        await makeImporter().importFileURLs([file], linkFolderIfPossible: false)
        let copy = music.appendingPathComponent("Attachment.wav")
        XCTAssertTrue(FileManager.default.fileExists(atPath: copy.path))
        XCTAssertNotEqual(protection(of: copy), .complete)
    }

    @MainActor
    func testUnlinkingAFolderDuringAScanLosesNoSongsOfOtherFolders() async throws {
        let importer = makeImporter()
        let (drive, _) = try await linkOneRatedSong(with: importer)
        let other = folder.appendingPathComponent("Other", isDirectory: true)
        try writeTone("Old.wav", pitch: 600, in: other)
        await importer.importFileURLs([other], linkFolderIfPossible: true)
        let first = try XCTUnwrap(importer.linkedFolders.first { $0.displayName == "Music" })
        // Both folders have something new.
        for index in 0..<3 { try writeTone("New \(index).wav", pitch: 700 + Double(index) * 40, in: drive) }
        try writeTone("New.wav", pitch: 900, in: other)

        let scan = Task { await importer.rescanLinkedFoldersNow() }
        while !importer.isImporting { await Task.yield() }
        await importer.unlinkFolder(id: first.id)
        await scan.value
        let names = try await database.fetchAllTracks().map { URL(fileURLWithPath: $0.filePath).lastPathComponent }
        XCTAssertEqual(names.sorted(), ["New.wav", "Old.wav"])
        XCTAssertEqual(importer.lastImportReport?.failedCount, 0)
        XCTAssertEqual(importer.linkedFolders.map(\.displayName), ["Other"])
    }

    // MARK: - The Music app

    func testASongOfTheMusicAppIsRecognisedTheSecondTime() throws {
        let name = "audio.sonokeep.tests.journey"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let song = UUID()
        MusicAppSongs.remember(UInt64.max, as: song, defaults: defaults)
        MusicAppSongs.remember(0, as: UUID(), defaults: defaults)
        XCTAssertEqual(MusicAppSongs.song(for: UInt64.max, defaults: defaults), song)
        XCTAssertNil(MusicAppSongs.song(for: 0, defaults: defaults), "Not a song")
        XCTAssertNil(MusicAppSongs.song(for: 7, defaults: defaults))
    }

    /// The file of a song was gone, and the Music app still had the song. A second import skipped it as one the library
    /// has already, so it stayed silent for good. The file iOS exports now is never the same as the first one.
    @MainActor
    func testASongOfTheMusicAppThatLostItsFileGetsItAgain() async throws {
        let importer = makeImporter()
        let exported = folder.appendingPathComponent("Exported", isDirectory: true)
        func add(_ file: URL, to lost: Track? = nil) async throws -> Track? {
            let outcome = await importer.importExportedAppleMusicFile(
                exportedURL: file, suggestedFilename: "Song.wav", lostSong: lost, database: database
            )
            guard case .imported(let song) = outcome else { return nil }
            try await database.upsertTrack(song)
            return song
        }
        let first = try await add(writeTone("Song.wav", pitch: 440, in: exported))
        let song = try XCTUnwrap(first)
        try await database.changeMobileTracks([song.id]) { $0.isLoved = true; return true }
        try FileManager.default.removeItem(atPath: song.filePath)

        let second = try await add(writeTone("Song 2.wav", pitch: 550, in: exported), to: song)
        XCTAssertEqual(second?.id, song.id)
        let all = try await database.fetchAllTracks()
        let kept = try XCTUnwrap(all.first)
        XCTAssertEqual(all.count, 1)
        XCTAssertTrue(kept.isLoved)
        XCTAssertNotEqual(kept.contentSHA256, song.contentSHA256)
        XCTAssertTrue(FileManager.default.fileExists(atPath: kept.filePath))
    }

    // MARK: - The same music in two places

    @MainActor
    func testACopyInALinkedFolderIsReadOnlyOnce() async throws {
        let importer = makeImporter()
        let drive = folder.appendingPathComponent("Drive", isDirectory: true)
        let copy = try writeTone("Song.wav", pitch: 440, in: drive)
        await importer.importFileURLs([copy], linkFolderIfPossible: false)
        await importer.importFileURLs([drive], linkFolderIfPossible: true)
        let own = try await database.fetchAllTracks()
        XCTAssertEqual(own.count, 1)
        XCTAssertNil(own.first?.sourceID)

        // Other music with the same size and date. Only reading the file again would tell.
        let written = try copy.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
        try writeTone("Song.wav", pitch: 880, in: drive)
        try FileManager.default.setAttributes([.modificationDate: try XCTUnwrap(written)], ofItemAtPath: copy.path)
        await importer.rescanLinkedFolders()
        var count = try await database.fetchTrackCount()
        XCTAssertEqual(count, 1, "The file was not read again")

        // A new date makes it another file.
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: 60)], ofItemAtPath: copy.path)
        await importer.rescanLinkedFolders()
        count = try await database.fetchTrackCount()
        XCTAssertEqual(count, 2)
    }

    @MainActor
    func testTheCopyInALinkedFolderTakesOverWhenTheSongIsRemoved() async throws {
        let importer = makeImporter()
        let drive = folder.appendingPathComponent("Drive", isDirectory: true)
        let copy = try writeTone("Song.wav", pitch: 440, in: drive)
        await importer.importFileURLs([copy], linkFolderIfPossible: false)
        await importer.importFileURLs([drive], linkFolderIfPossible: true)
        let own = try await database.fetchAllTracks()
        try await database.deleteTracks(ids: own.map(\.id))
        await importer.rescanLinkedFolders()
        let songs = try await database.fetchAllTracks()
        XCTAssertEqual(songs.count, 1)
        XCTAssertNotNil(songs.first?.sourceID)
    }

    @MainActor
    func testTheQueueFindsASongWhoseDriveHasAnotherPath() async throws {
        let first = try writeTone("Song.wav", pitch: 440, in: folder.appendingPathComponent("Before"))
        let second = try writeTone("Song.wav", pitch: 440, in: folder.appendingPathComponent("After"))
        let song = Track(filePath: first.path, title: "Song")
        let other = Track(filePath: "/music/other.flac", title: "Other")
        try await database.upsertTracks([song, other])
        let store = MobileLibraryStore(database: database, inMemory: true)
        await store.reload()
        let told = expectation(description: "The player hears about the song that moved")
        store.onTrackUpdated = { updated in
            XCTAssertEqual(updated.id, song.id)
            XCTAssertEqual(updated.filePath, second.path)
            told.fulfill()
        }
        try await database.changeMobileTracks([song.id]) { track in
            track.filePath = second.path
            return true
        }
        await store.reload()
        await fulfillment(of: [told], timeout: 10)
    }
}

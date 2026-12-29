import Combine
import SonoKeepCore
import XCTest
@testable import SonoKeep

/// A scan that did not see everything must not remove anything: not the song, not its heart, rating or plays.
final class MobileScanSafetyTests: XCTestCase {
    private var folder: URL!
    private var database: LibraryDatabase!

    override func setUpWithError() throws {
        try super.setUpWithError()
        folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("SonoKeepScanSafety-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        database = try LibraryDatabase(inMemory: true)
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
            musicDirectoryURL: folder.appendingPathComponent("Music", isDirectory: true),
            artworkCacheDirectoryURL: folder.appendingPathComponent("Artwork", isDirectory: true),
            shareInboxDirectoryURL: folder.appendingPathComponent("ShareInbox", isDirectory: true),
            linkedFoldersStore: LinkedFoldersStore(storageURL: folder.appendingPathComponent("linked-folders.json"))
        )
    }

    /// A short tone. Every `pitch` is another song. `tags` are the title and the number of the song.
    private func writeTone(
        _ name: String, pitch: Double, seconds: Double = 0.25, tags: (title: String, number: Int)? = nil, in directory: URL
    ) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let rate = 44_100
        var samples = Data()
        for frame in 0..<Int(Double(rate) * seconds) {
            let value = sin(2.0 * Double.pi * pitch * Double(frame) / Double(rate)) * 12_000.0
            withUnsafeBytes(of: Int16(value).littleEndian) { samples.append(contentsOf: $0) }
        }
        var file = Data()
        func text(_ value: String) { file.append(contentsOf: Array(value.utf8)) }
        func number<T: FixedWidthInteger>(_ value: T) { withUnsafeBytes(of: value.littleEndian) { file.append(contentsOf: $0) } }
        var list = Data()
        if let tags {
            list.append(contentsOf: Array("INFO".utf8))
            for (key, value) in [("INAM", tags.title), ("ITRK", String(tags.number))] {
                var bytes = Array(value.utf8) + [0]
                if bytes.count % 2 == 1 { bytes.append(0) }
                list.append(contentsOf: Array(key.utf8))
                withUnsafeBytes(of: UInt32(bytes.count).littleEndian) { list.append(contentsOf: $0) }
                list.append(contentsOf: bytes)
            }
        }
        text("RIFF"); number(UInt32(36 + samples.count + (list.isEmpty ? 0 : 8 + list.count))); text("WAVE")
        text("fmt "); number(UInt32(16)); number(UInt16(1)); number(UInt16(1))
        number(UInt32(rate)); number(UInt32(rate * 2)); number(UInt16(2)); number(UInt16(16))
        text("data"); number(UInt32(samples.count))
        file.append(samples)
        if !list.isEmpty {
            text("LIST"); number(UInt32(list.count))
            file.append(list)
        }
        try file.write(to: directory.appendingPathComponent(name))
    }

    /// Links a folder with `Artist/Song 0.wav` and so on, and rates every song.
    @MainActor
    private func linkRatedSongs(_ count: Int, with importer: MobileImportManager) async throws -> (drive: URL, ids: Set<UUID>) {
        let drive = folder.appendingPathComponent("Drive", isDirectory: true)
        let artist = drive.appendingPathComponent("Artist", isDirectory: true)
        for index in 0..<count { try writeTone("Song \(index).wav", pitch: 300 + Double(index) * 40, in: artist) }
        await importer.importFileURLs([drive], linkFolderIfPossible: true)
        let songs = try await database.fetchAllTracks()
        XCTAssertEqual(songs.count, count)
        for var song in songs {
            song.rating = 80
            try await database.upsertTrack(song)
        }
        return (drive, Set(songs.map(\.id)))
    }

    @MainActor
    private func assertSongs(_ ids: Set<UUID>, line: UInt = #line) async throws -> [Track] {
        let songs = try await database.fetchAllTracks()
        XCTAssertEqual(Set(songs.map(\.id)), ids, line: line)
        XCTAssertTrue(songs.allSatisfy { $0.rating == 80 }, line: line)
        return songs
    }

    @MainActor
    func testStopDuringARescanKeepsTheSongsOfARenamedFolder() async throws {
        let importer = makeImporter()
        let (drive, ids) = try await linkRatedSongs(4, with: importer)
        try FileManager.default.moveItem(
            at: drive.appendingPathComponent("Artist"), to: drive.appendingPathComponent("The Artist")
        )
        let watcher = importer.$importFraction.sink { fraction in
            if let fraction, fraction > 0 { MainActor.assumeIsolated { importer.stopImport() } }
        }
        await importer.rescanLinkedFoldersNow()
        watcher.cancel()
        XCTAssertEqual(importer.lastImportReport?.wasStopped, true)
        let stopped = try await assertSongs(ids)
        XCTAssertTrue(stopped.contains(where: \.isOffline), "Not found yet, and not forgotten")

        await importer.rescanLinkedFoldersNow()
        let found = try await assertSongs(ids)
        XCTAssertTrue(found.allSatisfy { !$0.isOffline && $0.filePath.contains("/The Artist/") })
    }

    @MainActor
    func testARenamedFolderThatIsOnlyInICloudKeepsItsSongs() async throws {
        let importer = makeImporter()
        let (drive, ids) = try await linkRatedSongs(2, with: importer)
        // One song has another name now, and iOS removed its file to make room.
        let artist = drive.appendingPathComponent("Artist", isDirectory: true)
        try FileManager.default.removeItem(at: artist.appendingPathComponent("Song 1.wav"))
        try Data("stand-in".utf8).write(to: artist.appendingPathComponent(".Better Name.wav.icloud"))
        await importer.rescanLinkedFolders()
        let songs = try await assertSongs(ids)
        XCTAssertEqual(songs.filter(\.isOffline).count, 1)
    }

    @MainActor
    func testAMovedFileThatCanNotBeReadKeepsItsSongAndOthersCanStillBeRemoved() async throws {
        let importer = makeImporter()
        let (drive, ids) = try await linkRatedSongs(3, with: importer)
        let artist = drive.appendingPathComponent("Artist", isDirectory: true)
        let album = drive.appendingPathComponent("Album", isDirectory: true)
        try FileManager.default.createDirectory(at: album, withIntermediateDirectories: true)
        // The cable was loose: the file is in its new place, but what arrives is not music.
        try FileManager.default.removeItem(at: artist.appendingPathComponent("Song 0.wav"))
        try Data(repeating: 0, count: 500).write(to: album.appendingPathComponent("Song 0.wav"))
        await importer.rescanLinkedFolders()
        _ = try await assertSongs(ids)

        try FileManager.default.removeItem(at: artist.appendingPathComponent("Song 1.wav"))
        await importer.rescanLinkedFolders()
        let left = try await database.fetchAllTracks()
        XCTAssertEqual(left.count, 2, "One damaged file does not stop the library from following the folder")
    }

    @MainActor
    func testASongMovedToAnotherLinkedFolderStaysTheSameSong() async throws {
        let importer = makeImporter()
        let (drive, ids) = try await linkRatedSongs(2, with: importer)
        // It is scanned after "Drive": the song is missing first and found later.
        let second = folder.appendingPathComponent("Shelf", isDirectory: true)
        try writeTone("Other.wav", pitch: 900, in: second)
        await importer.importFileURLs([second], linkFolderIfPossible: true)
        let shelf = try XCTUnwrap(importer.linkedFolders.first { $0.rootPath.hasSuffix("/Shelf") })
        try FileManager.default.moveItem(
            at: drive.appendingPathComponent("Artist/Song 0.wav"), to: second.appendingPathComponent("Song 0.wav")
        )
        await importer.rescanLinkedFolders()

        let songs = try await database.fetchAllTracks()
        XCTAssertEqual(songs.count, 3)
        XCTAssertTrue(ids.isSubset(of: Set(songs.map(\.id))))
        let moved = try XCTUnwrap(songs.first { $0.filePath.hasSuffix("/Shelf/Song 0.wav") })
        XCTAssertTrue(ids.contains(moved.id))
        XCTAssertEqual(moved.rating, 80)
        XCTAssertEqual(moved.sourceID, shelf.id)
        XCTAssertEqual(moved.relativePath, "Song 0.wav")
        XCTAssertFalse(moved.isOffline)
    }

    /// The first song was deleted and the others were numbered anew, or two songs changed their names. Every song played the
    /// music of its neighbour then.
    @MainActor
    func testSongsThatGetTheNameOfAnotherOneKeepTheirOwnMusic() async throws {
        let importer = makeImporter()
        let drive = folder.appendingPathComponent("Drive", isDirectory: true)
        func place(_ index: Int) -> URL { drive.appendingPathComponent("Song \(index).wav") }
        func rename(_ old: Int, _ new: Int) throws { try FileManager.default.moveItem(at: place(old), to: place(new)) }
        for index in 0..<4 {
            try writeTone("Song \(index).wav", pitch: 300 + Double(index) * 40, in: drive)
            try FileManager.default.setAttributes(
                [.modificationDate: Date(timeIntervalSince1970: 1_700_000_000 + Double(index) * 100)], ofItemAtPath: place(index).path
            )
        }
        await importer.importFileURLs([drive], linkFolderIfPossible: true)
        func songs() async throws -> [String: UUID] {
            let all = try await database.fetchAllTracks()
            XCTAssertTrue(all.allSatisfy { !$0.isOffline })
            XCTAssertEqual(Set(all.map(\.filePath)).count, all.count, "Two songs with one file")
            return Dictionary(all.map { (URL(fileURLWithPath: $0.filePath).lastPathComponent, $0.id) }, uniquingKeysWith: { first, _ in first })
        }
        let before = try await songs()
        XCTAssertEqual(before.count, 4)

        try FileManager.default.removeItem(at: place(0))
        for index in 1..<4 { try rename(index, index - 1) }
        await importer.rescanLinkedFolders()
        let numbered = try await songs()
        XCTAssertEqual(numbered, ["Song 0.wav": before["Song 1.wav"], "Song 1.wav": before["Song 2.wav"], "Song 2.wav": before["Song 3.wav"]]
            .compactMapValues { $0 })

        try rename(0, 9)
        try rename(1, 0)
        try rename(9, 1)
        await importer.rescanLinkedFolders()
        let swapped = try await songs()
        XCTAssertEqual(swapped, ["Song 0.wav": numbered["Song 1.wav"], "Song 1.wav": numbered["Song 0.wav"], "Song 2.wav": numbered["Song 2.wav"]]
            .compactMapValues { $0 })
    }

    /// Songs whose files have dates of their own, as in real life, each with stars.
    @MainActor
    private func linkNumberedSongs(_ count: Int, with importer: MobileImportManager) async throws -> (drive: URL, ids: [UUID]) {
        let drive = folder.appendingPathComponent("Drive", isDirectory: true)
        for index in 0..<count {
            try writeTone("Song \(index).wav", pitch: 300 + Double(index) * 40, in: drive)
            try FileManager.default.setAttributes(
                [.modificationDate: Date(timeIntervalSince1970: 1_700_000_000 + Double(index) * 100)],
                ofItemAtPath: drive.appendingPathComponent("Song \(index).wav").path
            )
        }
        await importer.importFileURLs([drive], linkFolderIfPossible: true)
        let songs = try await database.fetchAllTracks().sorted { $0.filePath < $1.filePath }
        XCTAssertEqual(songs.count, count)
        for var song in songs {
            song.rating = 80
            try await database.upsertTrack(song)
        }
        return (drive, songs.map(\.id))
    }

    /// Two songs changed their names on the Mac, and only one of the new files has come to the phone. The other song
    /// was removed, with its heart and its places in playlists.
    @MainActor
    func testASongWhoseNewFileIsStillInICloudIsNotForgottenWhenAnotherOneHasItsName() async throws {
        let importer = makeImporter()
        let (drive, ids) = try await linkNumberedSongs(2, with: importer)
        let first = drive.appendingPathComponent("Song 0.wav"), second = drive.appendingPathComponent("Song 1.wav")
        let standIn = drive.appendingPathComponent(".Song 1.wav.icloud"), away = folder.appendingPathComponent("Away.wav")
        try FileManager.default.moveItem(at: first, to: away)
        try FileManager.default.moveItem(at: second, to: first)
        try Data("stand-in".utf8).write(to: standIn)
        await importer.rescanLinkedFolders()
        let waiting = try await assertSongs(Set(ids))
        XCTAssertEqual(waiting.filter(\.isOffline).map(\.id), [ids[0]])

        try FileManager.default.removeItem(at: standIn)
        try FileManager.default.moveItem(at: away, to: second)
        await importer.rescanLinkedFolders()
        let songs = try await assertSongs(Set(ids))
        XCTAssertTrue(songs.allSatisfy { !$0.isOffline })
        XCTAssertEqual(songs.first { $0.id == ids[0] }?.filePath.hasSuffix("/Song 1.wav"), true)
        XCTAssertEqual(songs.first { $0.id == ids[1] }?.filePath.hasSuffix("/Song 0.wav"), true)
    }

    /// The first song was removed from the library, its file was deleted later, and the others were numbered anew. The one
    /// that has its name now was taken for the removed one, and its song was removed too.
    @MainActor
    func testASongThatGetsTheNameOfARemovedOneStays() async throws {
        let importer = makeImporter()
        let (drive, ids) = try await linkNumberedSongs(3, with: importer)
        let all = try await database.fetchAllTracks()
        let removed = try XCTUnwrap(all.first { $0.id == ids[0] })
        defer { if let folder = removed.sourceID { RemovedLinkedSongs.forget(folder: folder) } }
        try await database.deleteTracks(ids: [ids[0]])
        RemovedLinkedSongs.add([removed])
        await importer.rescanLinkedFolders()
        _ = try await assertSongs([ids[1], ids[2]])

        try FileManager.default.removeItem(at: drive.appendingPathComponent("Song 0.wav"))
        for index in 1..<3 {
            try FileManager.default.moveItem(
                at: drive.appendingPathComponent("Song \(index).wav"), to: drive.appendingPathComponent("Song \(index - 1).wav")
            )
        }
        for _ in 0..<2 {
            await importer.rescanLinkedFolders()
            let songs = try await assertSongs([ids[1], ids[2]])
            XCTAssertTrue(songs.allSatisfy { !$0.isOffline })
            XCTAssertEqual(songs.first { $0.id == ids[1] }?.filePath.hasSuffix("/Song 0.wav"), true)
            XCTAssertEqual(songs.first { $0.id == ids[2] }?.filePath.hasSuffix("/Song 1.wav"), true)
        }
    }

    /// A song was put in front and the others were numbered anew. Every heart and play went to the song before.
    @MainActor
    func testASongPutInFrontDoesNotGetTheHeartOfTheNext() async throws {
        let importer = makeImporter()
        let (drive, ids) = try await linkNumberedSongs(3, with: importer)
        for index in [2, 1, 0] {
            try FileManager.default.moveItem(
                at: drive.appendingPathComponent("Song \(index).wav"), to: drive.appendingPathComponent("Song \(index + 1).wav")
            )
        }
        try writeTone("Song 0.wav", pitch: 900, seconds: 0.5, in: drive)
        await importer.rescanLinkedFolders()
        let songs = try await database.fetchAllTracks().sorted { $0.filePath < $1.filePath }
        XCTAssertEqual(songs.map(\.rating), [0, 80, 80, 80])
        XCTAssertEqual(songs.dropFirst().map(\.id), ids)

        // Another file with the same name is still an edit of its song.
        try writeTone("Song 2.wav", pitch: 1_000, seconds: 0.75, in: drive)
        await importer.rescanLinkedFolders()
        let edited = try await database.fetchAllTracks().sorted { $0.filePath < $1.filePath }
        XCTAssertEqual(edited.map(\.id), songs.map(\.id))
        XCTAssertEqual(edited.map(\.rating), [0, 80, 80, 80])
    }

    /// The third song was deleted and a copy of the second one saved under its name. It was still listed, and played the
    /// music of the second.
    @MainActor
    func testASongDoesNotPlayACopyOfAnotherOneThatHasItsName() async throws {
        let importer = makeImporter()
        let drive = folder.appendingPathComponent("Drive", isDirectory: true)
        for index in 0..<3 { try writeTone("Song \(index).wav", pitch: 300, seconds: 0.25 + Double(index) * 0.25, in: drive) }
        await importer.importFileURLs([drive], linkFolderIfPossible: true)
        let all = try await database.fetchAllTracks()
        XCTAssertEqual(all.count, 3)
        let kept = Set(all.filter { !$0.filePath.hasSuffix("/Song 2.wav") }.map(\.id))
        let third = drive.appendingPathComponent("Song 2.wav")
        try FileManager.default.removeItem(at: third)
        try FileManager.default.copyItem(at: drive.appendingPathComponent("Song 1.wav"), to: third)
        for _ in 0..<2 {
            await importer.rescanLinkedFolders()
            let left = try await database.fetchAllTracks()
            XCTAssertEqual(Set(left.map(\.id)), kept)
        }
    }

    /// The first song was deleted on the Mac and the others were numbered anew, while iOS had removed all of them from the
    /// iPhone. The name of the last song is gone then, and that song was removed with its stars.
    @MainActor
    func testRenumberedSongsThatAreAllInICloudKeepTheirStars() async throws {
        let importer = makeImporter()
        let drive = folder.appendingPathComponent("Drive", isDirectory: true)
        func file(_ index: Int) -> URL { drive.appendingPathComponent("Song \(index).wav") }
        func standIn(_ index: Int) -> URL { drive.appendingPathComponent(".Song \(index).wav.icloud") }
        for index in 0..<3 { try writeTone("Song \(index).wav", pitch: 300, seconds: 0.25 + Double(index) * 0.25, in: drive) }
        await importer.importFileURLs([drive], linkFolderIfPossible: true)
        var ids: [UUID] = []
        for var song in try await database.fetchAllTracks().sorted(by: { $0.filePath < $1.filePath }) {
            song.rating = 80
            try await database.upsertTrack(song)
            ids.append(song.id)
        }
        let away = folder.appendingPathComponent("Away", isDirectory: true)
        try FileManager.default.moveItem(at: drive, to: away)
        try FileManager.default.createDirectory(at: drive, withIntermediateDirectories: true)
        for index in 1..<3 {
            let size = try XCTUnwrap(away.appendingPathComponent("Song \(index).wav").resourceValues(forKeys: [.fileSizeKey]).fileSize)
            let facts: [String: Any] = ["NSURLNameKey": "Song \(index - 1).wav", "NSURLFileSizeKey": size]
            try PropertyListSerialization.data(fromPropertyList: facts, format: .binary, options: 0).write(to: standIn(index - 1))
        }
        await importer.rescanLinkedFolders()
        _ = try await assertSongs(Set(ids))

        // The files arrive, and only the deleted song goes.
        for index in 1..<3 {
            try FileManager.default.removeItem(at: standIn(index - 1))
            try FileManager.default.moveItem(at: away.appendingPathComponent("Song \(index).wav"), to: file(index - 1))
        }
        await importer.rescanLinkedFolders()
        let songs = try await assertSongs([ids[1], ids[2]])
        XCTAssertTrue(songs.allSatisfy { !$0.isOffline })
        XCTAssertEqual(songs.first { $0.id == ids[2] }?.filePath.hasSuffix("/Song 1.wav"), true)
    }

    /// The first song was deleted, and the others got new file names and new numbers in their tags. The files are no longer
    /// the same then, and every song got the stars of the one before it.
    @MainActor
    func testSongsWithNewNamesAndNewTagsKeepTheirStars() async throws {
        let importer = makeImporter()
        let drive = folder.appendingPathComponent("Drive", isDirectory: true)
        func write(_ song: Int, number: Int) throws {
            try writeTone(
                "0\(number).wav", pitch: 300, seconds: 0.25 + Double(song) * 0.25, tags: ("Title \(song)", number), in: drive
            )
        }
        for index in 0..<4 { try write(index, number: index + 1) }
        await importer.importFileURLs([drive], linkFolderIfPossible: true)
        let before = try await database.fetchAllTracks()
        XCTAssertEqual(Set(before.map(\.title)), ["Title 0", "Title 1", "Title 2", "Title 3"])
        for (index, song) in before.sorted(by: { $0.title < $1.title }).enumerated() {
            var rated = song
            rated.rating = (index + 1) * 20
            try await database.upsertTrack(rated)
        }
        try FileManager.default.removeItem(at: drive.appendingPathComponent("04.wav"))
        for index in 1..<4 { try write(index, number: index) }
        for _ in 0..<2 {
            await importer.rescanLinkedFolders()
            let songs = try await database.fetchAllTracks().sorted { $0.title < $1.title }
            XCTAssertEqual(songs.map(\.title), ["Title 1", "Title 2", "Title 3"])
            XCTAssertEqual(songs.map(\.rating), [40, 60, 80])
            XCTAssertEqual(songs.map(\.trackNumber), [1, 2, 3])
            XCTAssertEqual(songs.map(\.id), before.sorted { $0.title < $1.title }.dropFirst().map(\.id))
        }
    }

    /// Every start of the app looks at the folder. A song that is only in iCloud came back and went again each time, so the
    /// whole library was loaded once more and the Mac was told of the song.
    @MainActor
    func testASongInICloudIsNoNewsWithEveryLook() async throws {
        let importer = makeImporter()
        let (drive, _) = try await linkNumberedSongs(3, with: importer)
        let file = drive.appendingPathComponent("Song 1.wav"), away = folder.appendingPathComponent("Away.wav")
        let standIn = drive.appendingPathComponent(".Song 1.wav.icloud")
        var messages = 0
        let observer = NotificationCenter.default.addObserver(
            forName: .sonoKeepMobileLibraryDidChange, object: nil, queue: nil
        ) { _ in MainActor.assumeIsolated { messages += 1 } }
        defer { NotificationCenter.default.removeObserver(observer) }
        func offline() async throws -> [String] {
            try await database.fetchAllTracks().filter(\.isOffline).map { URL(fileURLWithPath: $0.filePath).lastPathComponent }
        }

        try FileManager.default.moveItem(at: file, to: away)
        try Data("stand-in".utf8).write(to: standIn)
        await importer.rescanLinkedFolders()
        var names = try await offline()
        XCTAssertEqual(names, ["Song 1.wav"])
        XCTAssertEqual(messages, 1)
        for _ in 0..<3 { await importer.rescanLinkedFolders() }
        names = try await offline()
        XCTAssertEqual(names, ["Song 1.wav"])
        XCTAssertEqual(messages, 1, "Nothing changed, so nothing is loaded again")

        try FileManager.default.removeItem(at: standIn)
        try FileManager.default.moveItem(at: away, to: file)
        await importer.rescanLinkedFolders()
        names = try await offline()
        XCTAssertEqual(names, [])
        XCTAssertEqual(messages, 2)
    }

    @MainActor
    func testASongRemovedWhileItsChangedFileIsReadStaysRemoved() async throws {
        let importer = makeImporter()
        let (drive, ids) = try await linkRatedSongs(3, with: importer)
        let artist = drive.appendingPathComponent("Artist", isDirectory: true)
        for index in 0..<3 {
            try writeTone("Song \(index).wav", pitch: 900 + Double(index) * 40, in: artist)
            try FileManager.default.setAttributes(
                [.modificationDate: Date().addingTimeInterval(60)],
                ofItemAtPath: artist.appendingPathComponent("Song \(index).wav").path
            )
        }
        let before = try await database.fetchAllTracks()
        let last = try XCTUnwrap(before.first { $0.filePath.hasSuffix("/Song 2.wav") })
        defer { if let folder = last.sourceID { RemovedLinkedSongs.forget(folder: folder) } }

        // The songs are read in the order of their names. The last one goes while the one before it is read.
        let database = try XCTUnwrap(self.database)
        var isRemoved = false
        let watcher = importer.$importFraction.sink { fraction in
            guard let fraction, fraction > 0, !isRemoved else { return }
            isRemoved = true
            let done = DispatchSemaphore(value: 0)
            Task.detached {
                _ = try? await database.deleteTracks(ids: [last.id])
                done.signal()
            }
            _ = done.wait(timeout: .now() + 10)
            RemovedLinkedSongs.add([last])
        }
        await importer.rescanLinkedFoldersNow()
        watcher.cancel()

        XCTAssertTrue(isRemoved)
        _ = try await assertSongs(ids.subtracting([last.id]))
    }
}

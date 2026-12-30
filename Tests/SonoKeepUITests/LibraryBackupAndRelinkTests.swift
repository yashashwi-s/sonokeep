import XCTest
@testable import SonoKeepCore
@testable import SonoKeepMetadata
@testable import SonoKeepUI

/// Backups must be made, must open again, and must never replace the current library. Files moved in Finder must get their
/// songs back, and only their own.
@MainActor
final class LibraryBackupAndRelinkTests: XCTestCase {

    private var tempDir: URL!
    private var musicDir: URL!
    private var appData: URL!
    private var state: AppState!
    private var source: LibrarySource!

    override func setUp() async throws {
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("SonoKeepBackup-\(UUID().uuidString)", isDirectory: true)
        musicDir = tempDir.appendingPathComponent("Music", isDirectory: true)
        appData = tempDir.appendingPathComponent("AppData", isDirectory: true)
        for folder in [musicDir!, appData!] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        try await openState()
        source = LibrarySource(name: "Music", rootPath: musicDir.path, watchEnabled: false, lastScanDate: Date())
        try await state.database.upsertSource(source)
        state.sources = [source]
    }

    override func tearDown() async throws {
        await state?.database.close()
        state = nil
        if let tempDir { try? FileManager.default.removeItem(at: tempDir) }
    }

    private func openState() async throws {
        state = AppState(
            appDataDirectory: appData, inMemory: false, launchOverrides: LaunchOverrides(suppressOnboarding: true)
        )
        await state.bootstrap()
    }

    // MARK: - When to back up, what to keep

    func testBackupIsDueByTheAgeOfTheNewestOne() {
        let now = Date()
        XCTAssertEqual(AppState.nextBackupDate(after: nil, intervalHours: 24, now: now), now)
        XCTAssertLessThanOrEqual(AppState.nextBackupDate(after: now.addingTimeInterval(-25 * 3_600), intervalHours: 24, now: now), now)
        XCTAssertEqual(
            AppState.nextBackupDate(after: now.addingTimeInterval(-3_600), intervalHours: 24, now: now),
            now.addingTimeInterval(23 * 3_600)
        )
        // A clock that was set wrong once must not stop backups for years.
        XCTAssertEqual(
            AppState.nextBackupDate(after: now.addingTimeInterval(900 * 86_400), intervalHours: 24, now: now),
            now.addingTimeInterval(24 * 3_600)
        )
    }

    func testOldBackupsKeepOnePerDay() throws {
        let noon = try XCTUnwrap(Calendar.current.date(bySettingHour: 12, minute: 0, second: 0, of: Date()))
        func file(_ name: String, daysAgo: Int, minutes: Int = 0) -> LibraryBackupFile {
            let day = Calendar.current.date(byAdding: .day, value: -daysAgo, to: noon)!
            return LibraryBackupFile(url: URL(fileURLWithPath: "/b/\(name)"), date: day.addingTimeInterval(Double(minutes) * 60), size: 1)
        }
        let today = (0..<8).map { file("today\($0)", daysAgo: 0, minutes: -$0) }
        let earlier = (1...5).map { file("day\($0)", daysAgo: $0) }
        let removed = AppState.backupsToRemove(today + earlier).map(\.url.lastPathComponent)
        XCTAssertEqual(removed, ["today5", "today6", "today7"], "Many backups in one day must not push out the earlier days")

        let days = (0..<14).map { file("day\($0)", daysAgo: $0) }
        XCTAssertEqual(AppState.backupsToRemove(days).map(\.url.lastPathComponent), ["day10", "day11", "day12", "day13"])
        XCTAssertTrue(AppState.backupsToRemove(Array(days.prefix(10))).isEmpty)
    }

    func testEmptyLibraryMakesNoAutomaticBackup() async throws {
        let isSaved = await state.createDatabaseBackup(silent: true)
        XCTAssertFalse(isSaved)
        let backups = await state.libraryBackups()
        XCTAssertTrue(backups.isEmpty)
    }

    /// Someone who believes in backups that are not made loses everything one day. Said every hour it would be in the way.
    func testAFailedAutomaticBackupIsSaidOnce() async throws {
        try await addSongs(2)
        // A file where the folder has to be.
        try Data("x".utf8).write(to: state.libraryBackupsFolder)
        state.toast = nil
        let first = await state.createDatabaseBackup(silent: true)
        XCTAssertFalse(first)
        XCTAssertEqual(state.toast?.title, String(localized: "Backup Failed"))
        XCTAssertEqual(state.toast?.isError, true)
        state.toast = nil
        await state.createDatabaseBackup(silent: true)
        XCTAssertNil(state.toast)

        try FileManager.default.removeItem(at: state.libraryBackupsFolder)
        let third = await state.createDatabaseBackup(silent: true)
        XCTAssertTrue(third)
        XCTAssertNil(state.toast, "A backup that works stays silent")
        try FileManager.default.removeItem(at: state.libraryBackupsFolder)
        try Data("x".utf8).write(to: state.libraryBackupsFolder)
        await state.createDatabaseBackup(silent: true)
        XCTAssertNotNil(state.toast)
    }

    func testOpeningABackupBringsItsAlbumNotes() async throws {
        try await addSongs(1)
        try await state.albumNotesStore.save(albumKey: "artist|album", albumTitle: "Album", albumArtist: "Artist", note: "From Lisbon")
        let isSaved = await state.createDatabaseBackup()
        XCTAssertTrue(isSaved)
        let backups = await state.libraryBackups()
        let backup = try XCTUnwrap(backups.first)
        try await state.albumNotesStore.delete(forKey: "artist|album")

        let outcome = await state.restoreLibraryBackup(from: backup.url)
        XCTAssertTrue(outcome.succeeded, outcome.errorMessage ?? "")
        let note = await state.albumNotesStore.note(forKey: "artist|album")
        XCTAssertEqual(note?.note, "From Lisbon")
    }

    // MARK: - Damage

    func testDamagedLibraryIsNeverKeptAsABackup() async throws {
        try await addSongs(400)
        let isSaved = await state.createDatabaseBackup()
        XCTAssertTrue(isSaved)
        let backups = await state.libraryBackups()
        let good = try XCTUnwrap(backups.first?.url)
        XCTAssertTrue(LibraryDatabase.isIntactLibrary(at: good))

        let damaged = tempDir.appendingPathComponent("damaged.sqlite")
        try FileManager.default.copyItem(at: good, to: damaged)
        try damageMiddle(of: damaged)
        XCTAssertFalse(LibraryDatabase.isIntactLibrary(at: damaged))
        XCTAssertThrowsError(try LibraryDatabase.copyLibraryFile(at: damaged, to: good)) {
            XCTAssertTrue($0 is LibraryFileDamagedError, "\($0)")
        }
        XCTAssertTrue(LibraryDatabase.isIntactLibrary(at: good), "The earlier backup stays when a new one fails")
        let left = try FileManager.default.contentsOfDirectory(atPath: good.deletingLastPathComponent().path)
        XCTAssertEqual(left.filter { $0.hasPrefix(".") }, [], "No unfinished copies stay behind")
    }

    func testDamagedLibraryAtLaunchOffersTheLatestGoodBackup() async throws {
        try await addSongs(3)
        await state.createManualPlaylist(name: "Kept", trackIDs: state.allTracks.map(\.id))
        let isSaved = await state.createDatabaseBackup()
        XCTAssertTrue(isSaved)
        let library = try XCTUnwrap(state.database.databaseURL)
        await state.database.close()
        state = nil

        let garbage = Data(repeating: 0x5A, count: 65_536)
        for ending in ["-wal", "-shm"] { try? FileManager.default.removeItem(atPath: library.path + ending) }
        try garbage.write(to: library)
        // A newer backup that is damaged as well is skipped.
        let folder = library.deletingLastPathComponent().appendingPathComponent("Backups", isDirectory: true)
        try garbage.write(to: folder.appendingPathComponent("library-backup-2999-01-01T00-00-00.sqlite"))

        try await openState()
        let notice = try XCTUnwrap(state.libraryRecoveryNotice)
        guard case .cannotOpen = notice.problem else { return XCTFail("\(notice.problem)") }
        let backup = try XCTUnwrap(notice.latestBackup)
        XCTAssertFalse(backup.url.lastPathComponent.contains("2999"))

        let outcome = await state.restoreLibraryBackup(from: backup.url)
        XCTAssertTrue(outcome.succeeded, outcome.errorMessage ?? "")
        XCTAssertNil(state.libraryRecoveryNotice)
        XCTAssertEqual(state.libraryStats.totalTracks, 3)
        XCTAssertEqual(state.manualPlaylists.first { $0.name == "Kept" }?.trackIDs.count, 3)
        XCTAssertFalse(state.isUsingInMemoryDatabase)
        XCTAssertEqual(try Data(contentsOf: library), garbage, "The damaged file stays for a later rescue")

        // The restored library is the one that opens next time.
        await state.database.close()
        state = nil
        try await openState()
        XCTAssertNil(state.libraryRecoveryNotice)
        XCTAssertEqual(state.libraryStats.totalTracks, 3)
    }

    /// After an update there may be no backup yet but the copy that was made before it. "There is no backup to go back to" was wrong.
    func testTheCopyFromBeforeAnUpdateIsOfferedToo() async throws {
        try await addSongs(3)
        let library = try XCTUnwrap(state.database.databaseURL)
        let copy = LibraryDatabase.preMigrationBackupURL(for: library, targetVersion: LibraryDatabase.currentSchemaVersion)
        try await state.database.createBackup(to: copy)
        await state.database.close()
        state = nil
        let good = try Data(contentsOf: library)
        for ending in ["-wal", "-shm"] { try? FileManager.default.removeItem(atPath: library.path + ending) }
        try Data(repeating: 0x5A, count: 65_536).write(to: library)

        try await openState()
        let backup = try XCTUnwrap(state.libraryRecoveryNotice?.latestBackup)
        XCTAssertEqual(backup.url.lastPathComponent, copy.lastPathComponent)
        let listed = await state.libraryBackups()
        XCTAssertEqual(listed, [], "It is no backup that could be cleared away one day")

        // Whoever does not open it gets the library back as soon as it can be read again.
        await state.database.close()
        state = nil
        try good.write(to: library)
        try await openState()
        XCTAssertNil(state.libraryRecoveryNotice)
        XCTAssertEqual(state.libraryStats.totalTracks, 3)

        await state.database.close()
        state = nil
        try Data(repeating: 0x5A, count: 65_536).write(to: library)
        try await openState()
        let outcome = await state.restoreLibraryBackup(from: copy)
        XCTAssertTrue(outcome.succeeded, outcome.errorMessage ?? "")
        XCTAssertEqual(state.libraryStats.totalTracks, 3)
        XCTAssertTrue(FileManager.default.fileExists(atPath: copy.path))
    }

    /// The main library opened instead, and from then on at every start.
    func testALibraryThatDidNotOpenIsTriedAgainAtTheNextStart() async throws {
        let other = try state.createNewLibrary(name: "Other")
        let there = await state.switchLibrary(to: other)
        XCTAssertTrue(there.succeeded, there.errorMessage ?? "")
        await state.database.close()
        state = nil
        let good = try Data(contentsOf: other.databaseFileURL)
        for ending in ["-wal", "-shm"] { try? FileManager.default.removeItem(atPath: other.databaseFileURL.path + ending) }
        try Data(repeating: 0x5A, count: 65_536).write(to: other.databaseFileURL)

        try await openState()
        XCTAssertEqual(state.activeLibraryDirectory.standardizedFileURL.path, appData.standardizedFileURL.path)
        state.updateActiveLibraryCatalogMetadata()
        await state.database.close()
        state = nil

        try good.write(to: other.databaseFileURL)
        try await openState()
        XCTAssertEqual(state.activeLibraryEntry?.id, other.id)
        XCTAssertFalse(state.isUsingInMemoryDatabase)
    }

    // MARK: - Opening a backup

    func testOpeningABackupLeavesTheCurrentLibraryAsItIs() async throws {
        try await addSongs(3)
        await state.createManualPlaylist(name: "Kept", trackIDs: state.allTracks.map(\.id))
        try await state.database.upsertSyncPeer(SyncPeerRecord(peerID: "phone", displayName: "Phone"))
        let isSaved = await state.createDatabaseBackup()
        XCTAssertTrue(isSaved)
        let backups = await state.libraryBackups()
        let backup = try XCTUnwrap(backups.first)
        let original = state.activeLibraryDirectory
        let backupBytes = try Data(contentsOf: backup.url)

        // The mistake the user wants to take back.
        try await state.database.deleteTracks(ids: Array(state.allTracks.map(\.id).prefix(2)))
        await state.reloadTracksFromDatabase()
        XCTAssertEqual(state.libraryStats.totalTracks, 1)

        let outcome = await state.restoreLibraryBackup(from: backup.url)
        XCTAssertTrue(outcome.succeeded, outcome.errorMessage ?? "")
        XCTAssertEqual(state.libraryStats.totalTracks, 3)
        XCTAssertEqual(state.manualPlaylists.first { $0.name == "Kept" }?.trackIDs.count, 3)
        XCTAssertEqual(state.sources.map(\.id), [source.id])
        XCTAssertEqual(state.libraryCatalog.count, 2)
        XCTAssertEqual(try Data(contentsOf: backup.url), backupBytes)
        let phones = try await state.database.fetchSyncPeers()
        XCTAssertEqual(phones, [], "The opened backup has no keys, so it must not list the devices of the first library")

        let first = try XCTUnwrap(state.libraryCatalog.first {
            URL(fileURLWithPath: $0.directoryPath).standardizedFileURL.path == original.standardizedFileURL.path
        })
        let back = await state.switchLibrary(to: first, stopActivePlayback: true)
        XCTAssertTrue(back.succeeded, back.errorMessage ?? "")
        XCTAssertEqual(state.libraryStats.totalTracks, 1)
    }

    /// The drive with the library that was open last is not connected.
    func testAMissingLibraryIsSaidAtLaunch() async throws {
        let folder = tempDir.appendingPathComponent("Drive/Library", isDirectory: true)
        let other = try state.createNewLibrary(name: "On the drive", at: folder)
        let there = await state.switchLibrary(to: other)
        XCTAssertTrue(there.succeeded, there.errorMessage ?? "")
        await state.database.close()
        state = nil
        let away = tempDir.appendingPathComponent("Away", isDirectory: true)
        try FileManager.default.moveItem(at: tempDir.appendingPathComponent("Drive"), to: away)

        try await openState()
        XCTAssertEqual(state.activeLibraryDirectory.standardizedFileURL.path, appData.standardizedFileURL.path)
        XCTAssertTrue(state.toast?.isError == true)
        XCTAssertTrue(state.toast?.detail?.contains("On the drive") == true, state.toast?.detail ?? "Nothing was said")
        XCTAssertTrue(state.libraryCatalog.contains { $0.id == other.id }, "It can be opened again when the drive is back")
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.path))
    }

    func testACopyThatCannotBeMadeLeavesNoFolder() async throws {
        let entry = try state.createNewLibrary(name: "Broken")
        try Data(repeating: 0x5A, count: 8_192).write(to: entry.databaseFileURL)
        let libraries = appData.appendingPathComponent("Libraries")
        let before = try FileManager.default.contentsOfDirectory(atPath: libraries.path)
        do {
            _ = try await state.duplicateLibrary(entry: entry, newName: "Copy")
            XCTFail("A damaged library cannot be copied")
        } catch {}
        XCTAssertEqual(Set(try FileManager.default.contentsOfDirectory(atPath: libraries.path)), Set(before))
        XCTAssertFalse(state.libraryCatalog.contains { $0.name == "Copy" })
    }

    func testFileThatIsNoLibraryIsRefused() async throws {
        try await addSongs(2)
        let before = state.activeLibraryDirectory
        let other = tempDir.appendingPathComponent("other.sqlite")
        try TestFixtures.rawSQLiteExec(at: other, sql: "CREATE TABLE notes (text TEXT);", createIfMissing: true)
        let text = tempDir.appendingPathComponent("text.sqlite")
        try Data("not a database".utf8).write(to: text)

        for file in [other, text, tempDir.appendingPathComponent("missing.sqlite")] {
            let outcome = await state.restoreLibraryBackup(from: file)
            XCTAssertFalse(outcome.succeeded, file.lastPathComponent)
            XCTAssertNotNil(outcome.errorMessage)
        }
        XCTAssertEqual(state.activeLibraryDirectory, before)
        XCTAssertEqual(state.libraryStats.totalTracks, 2)
        XCTAssertLessThanOrEqual(state.libraryCatalog.count, 1)
        let left = (try? FileManager.default.contentsOfDirectory(atPath: appData.appendingPathComponent("Libraries").path)) ?? []
        XCTAssertEqual(left, [], "A refused file leaves nothing behind")
    }

    // MARK: - Moved files

    func testMovedFilesAreFoundAndSongsOfTheSameNameStayApart() async throws {
        let one = try song("One/01 Intro.wav", title: "Intro", album: "One", seconds: 0.5)
        try song("Two/01 Intro.wav", title: "Intro", album: "Two", seconds: 3)
        await state.scanSource(source)
        let missing = try await row(at: one)
        // The file of the first album is gone for good; only the other album was moved out of the library folder.
        try FileManager.default.removeItem(at: one)
        let outside = tempDir.appendingPathComponent("Outside", isDirectory: true)
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        try FileManager.default.copyItem(
            at: musicDir.appendingPathComponent("Two/01 Intro.wav"), to: outside.appendingPathComponent("01 Intro.wav")
        )
        let matches = await FileRelinker.relinkMissingTracks(missing: [missing], searchRoots: [outside])
        XCTAssertEqual(matches, [], "The same file name on another album is another song")
    }

    func testFileOfASongInTheLibraryIsNotTakenByAGuess() async throws {
        let kept = try song("Kept/Song.wav", title: "Song", album: "Album", seconds: 1)
        await state.scanSource(source)
        let present = try await row(at: kept)
        var lost = present
        lost.id = UUID()
        lost.filePath = musicDir.appendingPathComponent("Lost/Song.flac").path
        lost.format = .flac
        lost.fileSize = 12_345
        lost.fileHash = nil
        let guess = await FileRelinker.relinkMissingTracks(
            missing: [lost], searchRoots: [musicDir], libraryPaths: [CanonicalPath.key(kept.path)]
        )
        XCTAssertEqual(guess, [])
        let converted = await FileRelinker.relinkMissingTracks(missing: [lost], searchRoots: [musicDir])
        XCTAssertEqual(converted.map(\.trackID), [lost.id], "A converted file that belongs to no song is offered")
    }

    func testRelinkKeepsEverythingAndCanBeUndone() async throws {
        let old = try song("Old/Song.wav", title: "Song", album: "Album", seconds: 0.5)
        await state.scanSource(source)
        let track = try await row(at: old)
        await state.setTrackRating(trackID: track.id, rating: 80)
        await state.createManualPlaylist(name: "Mine", trackIDs: [track.id])

        // Moved to another library folder and already added there as a new song by a scan.
        let secondFolder = tempDir.appendingPathComponent("Second", isDirectory: true)
        try FileManager.default.createDirectory(at: secondFolder, withIntermediateDirectories: true)
        let second = LibrarySource(name: "Second", rootPath: secondFolder.path, watchEnabled: false, lastScanDate: Date())
        try await state.database.upsertSource(second)
        state.sources = [source, second]
        let moved = secondFolder.appendingPathComponent("Renamed.wav")
        try FileManager.default.moveItem(at: old, to: moved)
        var twin = track
        twin.id = UUID()
        twin.filePath = moved.path
        twin.sourceID = second.id
        twin.rating = 0
        twin.playCount = 4
        try await state.database.upsertTracks([twin])
        await state.createManualPlaylist(name: "New", trackIDs: [twin.id])
        await state.reloadTracksFromDatabase()

        let missing = try await row(id: track.id)
        let matches = await FileRelinker.relinkMissingTracks(
            missing: [missing], searchRoots: [secondFolder], libraryPaths: [CanonicalPath.key(moved.path)]
        )
        XCTAssertEqual(matches.map(\.trackID), [track.id])
        XCTAssertGreaterThanOrEqual(matches.first?.confidence ?? 0, FileRelinker.safeConfidence)

        // A library file that takes no changes: the song stays where it was, and is not there twice at the new place.
        try await state.database.execute("CREATE TRIGGER refuse BEFORE DELETE ON tracks BEGIN SELECT RAISE(ABORT, 'full'); END;")
        let refused = try? await state.relinkMovedFiles(matches)
        XCTAssertNil(refused)
        let untouched = try await row(id: track.id)
        XCTAssertEqual(untouched.filePath, track.filePath)
        try await state.database.execute("DROP TRIGGER refuse;")

        let count = try await state.relinkMovedFiles(matches)
        XCTAssertEqual(count, 1)

        let rows = try await state.database.fetchAllTracks()
        XCTAssertEqual(rows.map(\.id), [track.id], "The moved file is one song, not two")
        let linked = try XCTUnwrap(rows.first)
        XCTAssertEqual(CanonicalPath.key(linked.filePath), CanonicalPath.key(moved.path))
        XCTAssertEqual(linked.sourceID, second.id)
        XCTAssertEqual(linked.rating, 80)
        XCTAssertEqual(linked.playCount, 4)
        for name in ["Mine", "New"] {
            XCTAssertEqual(state.manualPlaylists.first { $0.name == name }?.trackIDs, [track.id], name)
        }

        // Undo puts the old place back, for example when the wrong file was chosen.
        let bytes = try Data(contentsOf: moved)
        let step = try XCTUnwrap(state.tagTransactions.first)
        let isUndone = await state.restoreTagTransaction(step)
        XCTAssertTrue(isUndone)
        let undone = try await row(id: track.id)
        XCTAssertEqual(undone.filePath, track.filePath)
        XCTAssertEqual(undone.sourceID, source.id)
        XCTAssertEqual(undone.rating, 80)
        XCTAssertEqual(try Data(contentsOf: moved), bytes, "Finding files again never writes to them")
    }

    func testAllSongsOfACueSheetFollowTheirFile() async throws {
        let audio = try song("Set/album.wav", title: "", album: "Album", seconds: 6)
        let sheet = musicDir.appendingPathComponent("Set/album.cue")
        try """
        PERFORMER "Artist"
        TITLE "Album"
        FILE "album.wav" WAVE
          TRACK 01 AUDIO
            TITLE "First"
            INDEX 01 00:00:00
          TRACK 02 AUDIO
            TITLE "Second"
            INDEX 01 00:02:00
          TRACK 03 AUDIO
            TITLE "Third"
            INDEX 01 00:04:00
        """.write(to: sheet, atomically: true, encoding: .utf8)
        await state.scanSource(source)
        let songs = try await state.database.fetchAllTracks().sorted { ($0.cueTrackNumber ?? 0) < ($1.cueTrackNumber ?? 0) }
        XCTAssertEqual(songs.map(\.title), ["First", "Second", "Third"])

        let folder = tempDir.appendingPathComponent("Elsewhere", isDirectory: true)
        try FileManager.default.moveItem(at: audio.deletingLastPathComponent(), to: folder)
        let matches = await FileRelinker.relinkMissingTracks(missing: songs, searchRoots: [folder])
        XCTAssertEqual(matches.map(\.trackID), songs.map(\.id))
        XCTAssertEqual(Set(matches.map(\.candidatePath)).count, 1)
        let count = try await state.relinkMovedFiles(matches)
        XCTAssertEqual(count, 3)
        let linked = try await state.database.fetchAllTracks()
        XCTAssertTrue(linked.allSatisfy { $0.filePath.contains("/Elsewhere/") && $0.cueSheetPath?.contains("/Elsewhere/") == true })
        XCTAssertEqual(Set(linked.compactMap(\.cueTrackNumber)), [1, 2, 3])
    }

    // MARK: - Helpers

    private func addSongs(_ count: Int) async throws {
        try await state.database.upsertTracks((0..<count).map {
            Track(sourceID: source.id, filePath: "/music/\($0).flac", format: .flac, title: "Song \($0)", artists: ["Artist"], album: "Album")
        })
        await state.reloadTracksFromDatabase()
    }

    @discardableResult
    private func song(_ name: String, title: String, album: String, seconds: Double) throws -> URL {
        let url = musicDir.appendingPathComponent(name)
        try TestFixtures.writeTaggedWAV(to: url, title: title, artist: "Artist", album: album, durationSeconds: seconds)
        return url
    }

    private func row(at url: URL) async throws -> Track {
        let key = CanonicalPath.key(url.path)
        let rows = try await state.database.fetchAllTracks()
        return try XCTUnwrap(rows.first { CanonicalPath.key($0.filePath) == key })
    }

    private func row(id: UUID) async throws -> Track {
        let rows = try await state.database.fetchTracks(ids: [id], includeBlobs: true)
        return try XCTUnwrap(rows.first)
    }

    private func damageMiddle(of url: URL) throws {
        var data = try Data(contentsOf: url)
        let start = data.count / 4096 / 3 * 4096
        data.replaceSubrange(start..<min(data.count, start + 4096 * 40), with: Data(repeating: 0xA5, count: min(data.count - start, 4096 * 40)))
        try data.write(to: url)
    }
}
